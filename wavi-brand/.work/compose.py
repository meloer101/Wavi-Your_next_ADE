import re
W='.work/'
def P(f, ids=None):
    s=open(W+f).read()
    return ''.join(re.findall(r'<path[^>]*/>',s))
def vb(f): return list(map(float,re.search(r'viewBox="([^"]+)"',open(W+f).read()).group(1).split()))
def svg(inner, box, extra=''):
    x,y,w,h=box
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x:.1f} {y:.1f} {w:.1f} {h:.1f}" fill="currentColor"{extra}>{inner}</svg>'
LIT={'A':'#D4F53C','B':'#CFC6FF','C':'#FFC52E'}
out={}
# A: woven symbol + Cardo wordmark (weave cut)
cap=137.7; k=1.12*cap/51; sy=-cap/2-31.5*k; sx=0
wm=f'<g transform="translate({64*k+0.32*cap:.1f} 0)">{P("wmA2.svg")}</g>'
sym=f'<g transform="translate({sx} {sy:.1f}) scale({k:.3f})">{P("symA.svg")}</g>'
out['A-lockup']=svg(P('wmA2.svg'),(-4,-cap-8,476,cap+16))
out['A-symbol']=svg(P('symA.svg'),(0,0,64,64))
# B: meander W replaces W
cap=148; k=cap/54.33; 
mw=f'<g transform="translate(0 {-cap:.1f}) scale({k:.3f}) translate(0 -4)">{P("symBw.svg")}</g>'
shift=64*k+0.10*cap-255.6
rest=''.join(p for p in re.findall(r'<path[^>]*/>',open(W+'wmB.svg').read()) if 'id="l0"' not in p)
out['B-lockup']=svg(mw+f'<g transform="translate({shift:.1f} 0)">{rest}</g>',(-4,-cap-16,561+shift+8,cap+20))
out['B-symbol']=svg(P('symBw.svg'),(0,4,64,54.33))
# C: pixel symbol + mono wordmark, lit square i dot
cap=147; k=cap/64
lit=lambda c: f'<rect x="26.5" y="26.5" width="11" height="11" rx="1.5" fill="{c}"/>'
sym=f'<g transform="translate(0 {-cap}) scale({k:.3f})">{P("symC.svg")}{lit(LIT["C"])}</g>'
dot=f'<rect x="333" y="-151" width="34" height="34" rx="4" fill="{LIT["C"]}"/>'
wm=f'<g transform="translate({64*k+0.36*cap:.1f} 0)">{P("wmC2.svg")}{dot}</g>'
out['C-lockup']=svg(sym+wm,(-4,-cap-6,64*k+0.36*cap+392,cap+12))
out['C-symbol']=svg(P('symC.svg')+lit(LIT['C']),(0,0,64,64))
for k2,v in out.items(): open(W+f'dirs/{k2}.svg','w').write(v)
print('ok')
