#!/usr/bin/env python3
"""Synthetic native-app replay; never opens the user's index or session data."""
import argparse, csv, datetime, hashlib, json, os, pathlib, plistlib, shutil, subprocess, time, uuid
p=argparse.ArgumentParser()
p.add_argument('--app',required=True);p.add_argument('--run-dir',required=True);p.add_argument('--label',required=True)
p.add_argument('--seconds',type=int,default=1800);p.add_argument('--schema',type=int,default=6)
p.add_argument('--reference-run');p.add_argument('--ui-audit',action='store_true')
p.add_argument('--warm-restart',action='store_true',help='Complete initial import, persist, then restart both versions before steady-state comparison')
a=p.parse_args(); run=pathlib.Path(a.run_dir).resolve()
if not str(run).startswith('/private/tmp/') or run.exists(): raise SystemExit('Use a new /private/tmp run directory')
run.mkdir(parents=True); data=run/'data'; sessions=data/'sessions/2026/09/05';sessions.mkdir(parents=True)
app=run/'Benchmark.app';shutil.copytree(a.app,app)
info=app/'Contents/Info.plist';pl=plistlib.loads(info.read_bytes());ident='local.codexmonitor.benchmark.'+uuid.uuid4().hex
pl['CFBundleIdentifier']=ident;pl['CFBundleName']='Token Monitor '+a.label;pl['CFBundleDisplayName']=pl['CFBundleName'];info.write_bytes(plistlib.dumps(pl))
subprocess.run(['codesign','--force','--deep','--sign','-',str(app)],check=True,capture_output=True)
for key,value in [('hasCompletedOnboarding','true'),('notifyQuota','false'),('notifyUsagePlan','false'),('showDockIcon','true')]:
 subprocess.run(['defaults','write',ident,key,'-bool',value],check=True,capture_output=True)
state={'schemaVersion':a.schema,'dataDirectoryIdentity':str(data),'offsets':{},'pathToSession':{},'sessions':{},'quotaByKind':[],'quotaHistory':[],'malformedLineCount':0,'unknownEventCount':0}
now=time.time(); apple=978307200; base=now-86400*6
reference=pathlib.Path(a.reference_run) if a.reference_run else None
reference_files={}
replay_lines=[]
if reference:
 reference_files={pathlib.Path(x['path']).name:x for x in json.loads((reference/'fixture-manifest.json').read_text())['files']}
 original=reference/'data'/reference_files['synthetic-0.jsonl']['path']
 with original.open('rb') as h:
  first=json.loads(h.readline());base=datetime.datetime.fromisoformat(first['timestamp'].replace('Z','+00:00')).timestamp()
  h.seek(reference_files['synthetic-0.jsonl']['bytes']);replay_lines=h.readlines()
iso=lambda x:datetime.datetime.fromtimestamp(x,datetime.timezone.utc).isoformat(timespec='milliseconds').replace('+00:00','Z')
usage=lambda n:{'input':n,'cached':n*8//10,'cacheWrite':0,'output':n//10,'reasoning':n//20,'total':n+n//10}
raw=lambda u:{'input_tokens':u['input'],'cached_input_tokens':u['cached'],'cache_write_input_tokens':0,'output_tokens':u['output'],'reasoning_output_tokens':u['reasoning'],'total_tokens':u['total']}
line=lambda typ,payload,t:json.dumps({'timestamp':iso(t),'type':typ,'payload':payload},separators=(',',':'))+'\n'
manifest=[]
for i in range(700):
 sid='synthetic-'+str(i);file=sessions/(sid+'.jsonl');model='gpt-5.6-sol';title='Synthetic task '+str(i)
 points=[];lines=[line('session_meta',{'id':sid,'cwd':'/synthetic/project-'+str(i//35)},base),line('turn_context',{'model':model,'effort':'high'},base)]
 for j in range(100):
  stamp=base+j*3600;u=usage((j+1)*1000)
  points.append({'id':str(uuid.uuid4()),'timestamp':stamp-apple,'delta':usage(1000),'model':model,'reasoningEffort':'high','serviceTier':'default','isLongContext':False})
  lines.append(line('event_msg',{'type':'token_count','info':{'total_token_usage':raw(u),'last_token_usage':raw(usage(1000)),'model_context_window':258400}},stamp))
 if reference:
  entry=reference_files[file.name]
  with (reference/'data'/entry['path']).open('rb') as h:file.write_bytes(h.read(entry['bytes']))
 else:file.write_text(''.join(lines))
 name=str(file);u=usage(100000)
 state['offsets'][name]=file.stat().st_size;state['pathToSession'][name]=sid
 state['sessions'][sid]={'id':sid,'filePath':name,'projectID':'/synthetic/project-'+str(i//35),'project':'Synthetic '+str(i//35),'conversationTitle':title,'model':model,'modelIsInferred':False,'reasoningEffort':'high','serviceTier':'default','sourceKind':'user','isFullyIndexed':True,'startedAt':base-apple,'updatedAt':now-apple if i==0 else base+99*3600-apple,'total':u,'lastCumulative':u,'lastRequest':usage(1000),'contextWindow':258400,'compactionCount':0,'usagePoints':points}
 manifest.append({'path':str(file.relative_to(data)),'sha256':hashlib.sha256(file.read_bytes()).hexdigest(),'bytes':file.stat().st_size})
(data/'session_index.jsonl').write_text('\n'.join(json.dumps({'id':'synthetic-'+str(i),'thread_name':name}) for i in range(700) for name in ('Old synthetic name','Synthetic task '+str(i)))+'\n')
store=run/'index.json';store.write_text(json.dumps(state,separators=(',',':')))
(run/'fixture-manifest.json').write_text(json.dumps({'sessions':700,'points':70000,'files':manifest},indent=2))
env=os.environ.copy();env.update(CODEX_MONITOR_DATA_DIR=str(data),CODEX_MONITOR_STORE_PATH=str(store),CODEX_MONITOR_QA='1')
if a.ui_audit:env['CODEX_MONITOR_UI_AUDIT']=str(run/'ui-audit')
log=(run/'app.log').open('w');proc=subprocess.Popen([str(app/'Contents/MacOS'/pl['CFBundleExecutable'])],env=env,stdout=log,stderr=subprocess.STDOUT)
(run/'run.json').write_text(json.dumps({'pid':proc.pid,'bundleID':ident,'app':str(app),'label':a.label,'seconds':a.seconds,'started':time.time(),'reference_run':a.reference_run,'note':'Monitor starts through its app startup hook. No UI action is requested; visible window state requires separate verification.'},indent=2))
print(json.dumps({'pid':proc.pid,'app':str(app),'run_dir':str(run)}),flush=True)
deadline=time.monotonic()+60
while time.monotonic()<deadline and proc.poll() is None:
 ready=run/'ready-state.json'
 if ready.exists():
  ready_state=json.loads(ready.read_text())
  if ready_state.get('sessionCount')==700 and not ready_state.get('indexing'):break
 time.sleep(.2)
else:
 proc.terminate();proc.wait(timeout=10)
 (run/'invalid.json').write_text(json.dumps({'reason':'Monitor never published the expected 700 sessions'}))
 raise SystemExit('Monitor readiness validation failed')
(run/'ready-verified.json').write_text(ready.read_text())
if a.warm_restart:
 # Keep the cold-import observations separate. Restart only this harness's child.
 time.sleep(5)
 cold={'pid':proc.pid,'ready':ready_state,'index_bytes':store.stat().st_size,
       'process':subprocess.check_output(['ps','-p',str(proc.pid),'-o','%cpu=,rss=,time='],text=True).strip()}
 (run/'cold-preparation.json').write_text(json.dumps(cold,indent=2))
 proc.terminate();proc.wait(timeout=10)
 for name in ['ready-state.json','publications.jsonl','ready-verified.json']:
  source=run/name
  if source.exists():source.rename(run/('cold-'+name))
 proc=subprocess.Popen([str(app/'Contents/MacOS'/pl['CFBundleExecutable'])],env=env,stdout=log,stderr=subprocess.STDOUT)
 metadata=json.loads((run/'run.json').read_text());metadata.update(pid=proc.pid,warm_restart=True,steady_started=time.time())
 (run/'run.json').write_text(json.dumps(metadata,indent=2))
 deadline=time.monotonic()+60
 while time.monotonic()<deadline and proc.poll() is None:
  if ready.exists():
   ready_state=json.loads(ready.read_text())
   if ready_state.get('sessionCount')==700 and not ready_state.get('indexing'):break
  time.sleep(.2)
 else:
  proc.terminate();proc.wait(timeout=10)
  (run/'invalid.json').write_text(json.dumps({'reason':'Warm restart did not become ready'}))
  raise SystemExit('Warm restart readiness failed')
 (run/'ready-verified.json').write_text(ready.read_text())
time.sleep(15);start=time.monotonic();last_write=0;n=100000;replayed=0
try:
 with (run/'samples.csv').open('w') as out:
  w=csv.writer(out);w.writerow(['elapsed_s','phase','cpu_percent','rss_kib','cpu_time','index_bytes','index_mtime_ns'])
  while time.monotonic()-start<a.seconds and proc.poll() is None:
   t=time.monotonic()-start;phase='idle' if t<600 else ('replay' if t<1200 else 'settle')
   if phase=='replay' and t-last_write>=2:
    appended_at=time.time();previous_n=n
    with (sessions/'synthetic-0.jsonl').open('ab') as f:
     if reference:
      target=min(len(replay_lines),int((t-600)/600*len(replay_lines))+1)
      while replayed<target:f.write(replay_lines[replayed]);replayed+=1;n+=1000
     else:
      n+=1000;u=usage(n)
      f.write(line('event_msg',{'type':'token_count','info':{'total_token_usage':raw(u),'last_token_usage':raw(usage(1000)),'model_context_window':258400}},time.time()).encode())
    if n!=previous_n:
     with (run/'appends.jsonl').open('a') as trace:trace.write(json.dumps({'at':appended_at,'total':usage(n)['total']})+'\n')
    last_write=t
   if phase=='settle' and reference and replayed<len(replay_lines):
    with (sessions/'synthetic-0.jsonl').open('ab') as f:
     while replayed<len(replay_lines):f.write(replay_lines[replayed]);replayed+=1;n+=1000
   result=subprocess.check_output(['ps','-p',str(proc.pid),'-o','%cpu=,rss=,time='],text=True).strip().split()
   stat=store.stat();w.writerow([round(t,3),phase,*result,stat.st_size,stat.st_mtime_ns]);out.flush()
   (run/'progress.json').write_text(json.dumps({'elapsed':round(t),'phase':phase,'pid':proc.pid}))
   time.sleep(2)
finally:
 # Stop only the child created by this harness, never a user's running monitor.
 proc.terminate()
 try:proc.wait(timeout=10)
 except subprocess.TimeoutExpired:proc.kill();proc.wait()
 log.close()
 (run/'complete.json').write_text(json.dumps({'elapsed':time.monotonic()-start,'exit_code':proc.returncode,'expected_final_total':usage(n)['total'],'bundleID':ident}))
