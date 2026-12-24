// A fake screen server (in place of a box), to test the screen's copy and paste keys in real browsers on a Mac.
//   node server.cjs NOVNC_DIR PORT [Cache-Control value]
// On connection it sends HELLO-FROM-BOX as "the text selected in the box", and prints the keys and pastes that arrive
const http = require('http'),
  fs = require('fs'),
  path = require('path'),
  crypto = require('crypto');
const [, , root, port, cache] = process.argv;
const t0 = Date.now();
const log = (s) => console.log(`${String(Date.now() - t0).padStart(6)} ${s}`);
const types = {
  '.html': 'text/html',
  '.js': 'text/javascript',
  '.css': 'text/css',
  '.svg': 'image/svg+xml',
  '.json': 'application/json',
};
const srv = http.createServer((q, r) => {
  if (q.url === '/log') {
    let b = '';
    q.on('data', (d) => (b += d)).on('end', () => (log('page  ' + b), r.end()));
    return;
  }
  const f = path.join(root, decodeURIComponent(new URL(q.url, 'http://x').pathname));
  if (!f.startsWith(path.resolve(root)) || !fs.existsSync(f) || fs.statSync(f).isDirectory())
    return r.writeHead(404).end();
  // Use an old date, like Debian's noVNC (browsers take it to mean "will not change for a while")
  const h = {
    'Content-Type': types[path.extname(f)] || 'application/octet-stream',
    'Last-Modified': 'Wed, 12 Mar 2025 19:25:30 GMT',
  };
  if (cache) h['Cache-Control'] = cache;
  r.writeHead(200, h);
  fs.createReadStream(f).pipe(r);
});
srv.on('upgrade', (q, s) => {
  const accept = crypto
    .createHash('sha1')
    .update(q.headers['sec-websocket-key'] + '258EAFA5-E914-47DA-95CA-C5AB0DC85B11')
    .digest('base64');
  s.write(
    `HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: ${accept}\r\n\r\n`,
  );
  const send = (b) => {
    const h = b.length < 126 ? Buffer.from([0x82, b.length]) : Buffer.alloc(b.length < 65536 ? 4 : 10);
    if (h.length === 4) ((h[0] = 0x82), (h[1] = 126), h.writeUInt16BE(b.length, 2));
    if (h.length === 10) ((h[0] = 0x82), (h[1] = 127), h.writeBigUInt64BE(BigInt(b.length), 2));
    s.write(Buffer.concat([h, b]));
  };
  let raw = Buffer.alloc(0),
    buf = Buffer.alloc(0),
    step = 0,
    drawn = false;
  const W = 800,
    H = 450;
  const steps = [
    // Ask for a password like a real box (anything is accepted)
    [12, () => send(Buffer.from([1, 2]))],
    [1, () => send(Buffer.alloc(16, 7))],
    [16, () => send(Buffer.alloc(4))],
    [
      1,
      () => {
        const b = Buffer.alloc(24);
        b.writeUInt16BE(W, 0);
        b.writeUInt16BE(H, 2);
        Buffer.from([32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0]).copy(b, 4);
        b.writeUInt32BE(4, 20);
        send(Buffer.concat([b, Buffer.from('fake')]));
        log('box   connected');
        const t = Buffer.from('HELLO-FROM-BOX'),
          c = Buffer.alloc(8);
        c[0] = 3;
        c.writeUInt32BE(t.length, 4);
        setTimeout(() => send(Buffer.concat([c, t])), 500);
      },
    ],
  ];
  const message = () => {
    const size =
      { 0: 20, 3: 10, 4: 8, 5: 6 }[buf[0]] ||
      (buf[0] === 2 && buf.length >= 4
        ? 4 + 4 * buf.readUInt16BE(2)
        : buf[0] === 6 && buf.length >= 8
          ? 8 + buf.readUInt32BE(4)
          : 0);
    if (!size) {
      if (![2, 6].includes(buf[0])) {
        log('box   unknown message ' + buf[0]);
        buf = Buffer.alloc(0);
      }
      return false;
    }
    if (buf.length < size) return false;
    const m = buf.subarray(0, size);
    buf = buf.subarray(size);
    if (m[0] === 4) log(`box   key ${m[1] ? 'down' : 'up  '} 0x${m.readUInt32BE(4).toString(16)}`);
    if (m[0] === 6) log('box   clipboard ' + JSON.stringify(m.subarray(8).toString('latin1')));
    if (m[0] === 3 && !drawn) {
      drawn = true;
      const h = Buffer.alloc(16);
      h.writeUInt16BE(1, 2);
      h.writeUInt16BE(W, 8);
      h.writeUInt16BE(H, 10);
      send(Buffer.concat([h, Buffer.alloc(W * H * 4, 0x60)]));
    }
    return true;
  };
  s.on('error', () => {});
  s.on('data', (d) => {
    raw = Buffer.concat([raw, d]);
    while (raw.length >= 6) {
      let n = raw[1] & 127,
        o = 2;
      if (n === 126) ((n = raw.readUInt16BE(2)), (o = 4));
      if (n === 127) ((n = Number(raw.readBigUInt64BE(2))), (o = 10));
      if (raw.length < o + 4 + n) break;
      const op = raw[0] & 15,
        key = raw.subarray(o, o + 4),
        p = Buffer.from(raw.subarray(o + 4, o + 4 + n)).map((x, i) => x ^ key[i & 3]);
      raw = raw.subarray(o + 4 + n);
      if (op === 8) {
        log('box   closed');
        s.end();
        return;
      }
      if (op < 3) buf = Buffer.concat([buf, p]);
    }
    for (;;) {
      if (step < steps.length) {
        if (buf.length < steps[step][0]) break;
        buf = buf.subarray(steps[step][0]);
        steps[step++][1]();
      } else if (!buf.length || !message()) break;
    }
  });
  send(Buffer.from('RFB 003.008\n'));
});
srv.listen(Number(port), '127.0.0.1', () => log('listening'));
