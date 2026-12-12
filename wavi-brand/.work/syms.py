import re,sys
W='.work/'
def paths(f): return ''.join(re.findall(r'(<path[^>]*/>)', open(W+f).read()))
rows=''
lit='<rect x="26.5" y="26.5" width="11" height="11" rx="1.5" fill="#ffc52e"/>'
for f in sys.argv[1:]:
    extra = lit if f=='symC.svg' else ''
    cells=''
    for bg,fg in (('#fff','#111'),('#111','#f2f2f2')):
      for s in (200,32,16):
        cells+=f'<span style="background:{bg};padding:20px;display:inline-flex"><svg fill="currentColor" width="{s}" height="{s}" viewBox="0 0 64 64" style="color:{fg}">{paths(f)}{extra}</svg></span>'
    rows+=f'<div style="display:flex;align-items:center">{cells}</div>'
open(W+'syms.html','w').write(f'<html><body style="margin:0;background:#fff">{rows}</body></html>')
