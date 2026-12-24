# Prints the screen size and the outer edges (left top right bottom) of the big windows, frames included. Run in a box
import ctypes as c
X=c.CDLL("libX11.so.6"); X.XOpenDisplay.restype=c.c_void_p
class A(c.Structure): _fields_=[(n,c.c_int) for n in("x","y","width","height","border_width","depth")]+[("visual",c.c_void_p),("root",c.c_ulong)]+[(n,c.c_int) for n in("cls","bg","wg","bs")]+[("p1",c.c_ulong),("p2",c.c_ulong),("su",c.c_int),("cm",c.c_ulong),("mi",c.c_int),("map_state",c.c_int)]+[("rest",c.c_char*64)]
d=c.c_void_p(X.XOpenDisplay(None)); X.XDefaultRootWindow.restype=c.c_ulong; r=c.c_ulong(X.XDefaultRootWindow(d))
def at(w): a=A(); X.XGetWindowAttributes(d,c.c_ulong(w),c.byref(a)); return a
q=[c.c_ulong(),c.c_ulong()]; k=c.POINTER(c.c_ulong)(); n=c.c_uint(); X.XQueryTree(d,r,c.byref(q[0]),c.byref(q[1]),c.byref(k),c.byref(n))
s=at(r.value); print("screen",s.width,s.height)
big=[a for a in map(at,k[:n.value]) if a.map_state==2 and a.width>200 and a.height>200]
for a in sorted(big,key=lambda a:a.x): print("window",a.x,a.y,a.x+a.width+2*a.border_width,a.y+a.height+2*a.border_width)
