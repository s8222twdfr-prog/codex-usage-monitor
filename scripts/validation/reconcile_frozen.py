#!/usr/bin/env python3
"""Independent integer-only reconciliation of a fixed, local JSONL manifest."""
import argparse, collections, hashlib, json, pathlib
p=argparse.ArgumentParser();p.add_argument('frozen');p.add_argument('audit_report');p.add_argument('output');a=p.parse_args()
root=pathlib.Path(a.frozen);manifest=json.loads((root/'frozen-manifest.json').read_text());actual=json.loads(pathlib.Path(a.audit_report).read_text())
fields=['input_tokens','cached_input_tokens','cache_write_input_tokens','output_tokens','reasoning_output_tokens','total_tokens'];short=['input','cached','cacheWrite','output','reasoning','total']
source_info={};turns={}
for entry in manifest['files']:
 with (root/entry['path']).open('rb') as h:
  first=json.loads(h.readline())['payload'];source_info[entry['path']]=first;ids=set()
  for line in h:
   if b'"task_started"' in line[:512]:
    try:
     e=json.loads(line);body=e.get('payload') or {}
     if body.get('type')=='task_started' and body.get('turn_id'):ids.add(body['turn_id'])
    except (ValueError,UnicodeError):pass
  turns[first['id']]=ids
results={};resets=[];unconfirmed=[];corrections=[];invalid=[]
for entry in manifest['files']:
 file=root/entry['path'];remaining=entry['complete_bytes'];last=None;acc=[0]*6;turn=None;usedturn=None;awaiting=False;sid=source_info[entry["path"]]["id"];model=None
 fork=source_info[entry["path"]].get("forked_from_id");inheriting=bool(fork);parent_turns=turns.get(fork)
 with file.open('rb') as h:
  while remaining>0:
   raw=h.readline();remaining-=len(raw)
   if not any(x in raw[:512] for x in [b'"session_meta"',b'"turn_context"',b'"token_count"',b'"task_started"',b'"thread_settings_applied"']):continue
   try:e=json.loads(raw)
   except (ValueError,UnicodeError):continue
   body=e.get('payload') or {};typ=e.get('type');sub=body.get('type')
   if typ=='session_meta':continue
   if typ=='turn_context':model=body.get('model') or model
   if sub=='thread_settings_applied':model=(body.get('thread_settings') or {}).get('model') or model
   if sub=='task_started':
    new=body.get('turn_id') or 'unknown-'+str(e.get('timestamp'))
    if inheriting:
     if parent_turns is None or new in parent_turns:continue
     inheriting=False
    if new!=turn:awaiting=True
    turn=new
   if sub!='token_count':continue
   info=body.get('info') or {};c=info.get('total_token_usage');recent=info.get('last_token_usage')
   if not c:continue
   v=[c.get(k,0) or 0 for k in fields]
   if any(not isinstance(x,int) for x in v) or min(v)<0 or v[5]!=v[0]+v[3] or any(k not in c for k in ['input_tokens','output_tokens','total_tokens']):
    invalid.append({'id':sid,'at':e.get('timestamp')});continue
   if inheriting:last=v;continue
   if v==last:continue
   if last is None:delta=v
   elif v[5]<last[5]:
    if not(awaiting and turn!=usedturn and recent==c):
     unconfirmed.append({'id':sid,'at':e.get('timestamp'),'previous':last[5],'next':v[5]});continue
    resets.append({'id':sid,'at':e.get('timestamp'),'previous':last[5],'next':v[5]});delta=v
   else:delta=[x-y for x,y in zip(v,last)]
   if min(delta)<0:corrections.append({'id':sid,'at':e.get('timestamp'),'delta':dict(zip(short,delta))})
   acc=[x+y for x,y in zip(acc,delta)];last=v
   if any(delta):awaiting=False;usedturn=turn
 if sid in results:raise SystemExit('Duplicate identity requires a separate prefix reconciliation: '+sid)
 if sid:results[sid]={'total':dict(zip(short,acc)),'model':model}
observed={s['id']:s for s in actual['sessions']};diff=[];invariants=[]
for sid in sorted(results.keys()|observed.keys()):
 if sid not in results or sid not in observed:diff.append({'id':sid,'reason':'identity missing'});continue
 for key in short:
  if results[sid]['total'][key]!=observed[sid]['total'][key]:diff.append({'id':sid,'field':key,'expected':results[sid]['total'][key],'actual':observed[sid]['total'][key]})
  if observed[sid]['pointSum'][key]!=observed[sid]['total'][key]:invariants.append({'id':sid,'field':key})
out={'source_count':len(manifest['files']),'session_count':len(results),'total':sum(s['total']['total'] for s in results.values()),'differences':diff,'invariant_failures':invariants,'confirmed_resets':resets,'unconfirmed_regressions':unconfirmed,'corrections':corrections,'invalid_counters':invalid,'incomplete_sessions':sum(not s['fullyIndexed'] for s in observed.values()),'manifest_sha256':hashlib.sha256((root/'frozen-manifest.json').read_bytes()).hexdigest()}
pathlib.Path(a.output).write_text(json.dumps(out,indent=2,ensure_ascii=False));print(json.dumps({k:v for k,v in out.items() if k not in ['confirmed_resets','unconfirmed_regressions','corrections','invalid_counters']},ensure_ascii=False))
if diff or invariants:raise SystemExit(1)
