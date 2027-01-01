#!/bin/zsh
# Install from the image, open it, look at it.
set -uo pipefail
cp -R "mn/Quantize AI.app" /Applications/; A="/Applications/Quantize AI.app"
open "$A"; sleep 25; screencapture -x s1.png; sleep 15
pgrep -f "$A/Contents/MacOS" >/dev/null && echo "@@ still open after 40 s" || { echo "@@ NOT RUNNING"; exit 1; }
osascript -e 'quit app "Quantize AI"' || pkill -f "$A/Contents/MacOS"; sleep 4
for s in quantize lab train chat library nvidia; do open -n "$A" --args --section $s --attach $PWD/s.gguf --capture $PWD/c-$s.png --after 7; for i in {1..30}; do [ -s c-$s.png ] && break; sleep 1; done; sleep 2; echo "@@ screen $s $(stat -f %z c-$s.png 2>/dev/null)"; done
ls ~/Library/Logs/DiagnosticReports 2>/dev/null | grep -i quantize && exit 1 || echo "@@ no crash report"
for f in s1 c-quantize c-lab c-chat; do [ -s $f.png ] || continue; sips -Z 1000 -s format jpeg -s formatOptions 40 $f.png --out $f.jpg >/dev/null; echo "@@IMG $f"; base64 -i $f.jpg | fold -w 4000; echo "@@END"; done
python3 -m venv pv && pv/bin/pip -q install pillow && pv/bin/python - <<'P'
import glob,os
from PIL import Image,ImageChops,ImageStat
n=sorted(glob.glob('mn/Quantize AI.app/Contents/Resources/scenes/*.jpg'));print('@@ scene pictures',len(n))
ims=[]
for f in n:
    o=f.replace('mn/','mo/',1);a=Image.open(f).convert('RGB');d=None
    if os.path.exists(o): d=round(sum(ImageStat.Stat(ImageChops.difference(a,Image.open(o).convert('RGB').resize(a.size))).mean)/3,2)
    print(os.path.basename(f),a.size,'difference from 1.6.1',d,'spread',round(max(ImageStat.Stat(a).stddev),1));ims.append(a.resize((160,100)))
w=8;s=Image.new('RGB',(160*w,100*((len(ims)+w-1)//w)))
for i,a in enumerate(ims): s.paste(a,(160*(i%w),100*(i//w)))
s.save('scenes.jpg',quality=45)
P
echo "@@IMG scenes"; base64 -i scenes.jpg | fold -w 4000; echo "@@END"
