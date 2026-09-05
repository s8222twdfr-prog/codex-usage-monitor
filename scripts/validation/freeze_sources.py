#!/usr/bin/env python3
"""Clone a fixed source list into a new private temporary audit directory.
No prompts or responses are copied into the project evidence directory.
"""
import argparse, hashlib, json, pathlib, subprocess, time
p=argparse.ArgumentParser();p.add_argument('source');p.add_argument('destination');a=p.parse_args()
source=pathlib.Path(a.source).resolve();dest=pathlib.Path(a.destination).resolve()
if not str(dest).startswith('/private/tmp/') or dest.exists():raise SystemExit('Requires a new /private/tmp destination')
files=sorted(f for name in ('sessions','archived_sessions') for f in (source/name).rglob('*.jsonl'))
dest.mkdir(parents=True);manifest=[]
for f in files:
 relative=f.relative_to(source);target=dest/relative;target.parent.mkdir(parents=True,exist_ok=True)
 before=f.stat();subprocess.run(['cp','-c',str(f),str(target)],check=True)
 digest=hashlib.sha256();size=0;complete=0
 with target.open('rb') as h:
  while True:
   chunk=h.read(1048576)
   if not chunk:break
   digest.update(chunk)
   if b'\n' in chunk:complete=size+chunk.rfind(b'\n')+1
   size+=len(chunk)
 manifest.append({'path':str(relative),'sha256':digest.hexdigest(),'bytes':size,'complete_bytes':complete,'source_inode':before.st_ino,'source_mtime_ns':before.st_mtime_ns})
 if len(manifest)%100==0:print('Frozen',len(manifest),'sources',flush=True)
# Names are unnecessary for numeric reconciliation and are deliberately excluded.
(dest/'frozen-manifest.json').write_text(json.dumps({'frozen_at':time.time(),'source_count':len(files),'files':manifest},indent=2))
print('Complete:',len(files),'files;',sum(x['bytes'] for x in manifest),'bytes',flush=True)
