import concurrent.futures as cf
import hashlib,http.client,json,os,re,socket,ssl,subprocess,sys,time
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
DATA=ROOT/'windows'/'build'/('core-test-'+str(int(time.time())))
DATA.mkdir(parents=True)
CTX=ssl._create_unverified_context() # Local isolated test host only; product pins certificates.
proc=subprocess.Popen([str(ROOT/'windows/build/core-reliability-test.exe'),str(DATA)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
LAST_SNAPSHOT={}
def snap():
    global LAST_SNAPSHOT
    try:
        value=json.loads((DATA/'snapshot.json').read_text(encoding='utf-8'))
        if value:LAST_SNAPSHOT=value
    except (OSError,ValueError):pass
    return LAST_SNAPSHOT
def until(fn,timeout=10):
    end=time.monotonic()+timeout
    while time.monotonic()<end:
        value=fn()
        if value:return value
        if proc.poll() is not None:raise AssertionError('host exited '+str(proc.returncode))
        time.sleep(.03)
    raise AssertionError('timeout: '+str(snap()))
def command(action,id=''):
    nonce=time.time_ns()//1000
    p=DATA/'command.tmp';p.write_text(json.dumps(dict(action=action,id=id,nonce=nonce)));p.replace(DATA/'command.json')
    if action=='quit':
        until(lambda:not (DATA/'command.json').exists())
    else:until(lambda:snap().get('commandNonce')==nonce)
def req(method,path,body=None,token=None,headers=None):
    c=http.client.HTTPSConnection('127.0.0.1',43975,context=CTX,timeout=15)
    h=dict(headers or {})
    if token:h['Authorization']='Bearer '+token
    if isinstance(body,dict):body=json.dumps(body).encode();h['Content-Type']='application/json'
    c.request(method,path,body,h);r=c.getresponse();data=r.read();status=r.status;c.close()
    try:data=json.loads(data)
    except ValueError:pass
    return status,data
def pair():
    for _ in range(3):
        status,data=req('POST','/v1/pair',dict(code=snap()['code'],deviceName='Reliability Test iPhone',clientId='test-client'))
        if status==200:return data['token']
        time.sleep(5.1)
    raise AssertionError((status,data))
def upload(name,content=b'hello',size=None):
    return req('POST','/v1/uploads',dict(name=name,size=len(content) if size is None else size,sha256=hashlib.sha256(content).hexdigest()),TOKEN)
def stream():
    c=http.client.HTTPSConnection('127.0.0.1',43975,context=CTX,timeout=5)
    c.request('GET','/v1/files/'+FILE+'/content',headers={'Authorization':'Bearer '+TOKEN})
    r=c.getresponse();assert r.status==200
    return c,r
def report(text):print('PASS '+text,flush=True)
try:
    S=until(lambda:snap() if snap().get('outgoing') else None)
    assert re.fullmatch(r'\d{6}',S['code']); assert S['name']; ID=S['deviceId']; FP=S['fingerprint'];FILE=S['outgoing'][0]['id']
    old=S['code'];command('regenerate');until(lambda:snap().get('code')!=old);assert re.fullmatch(r'\d{6}',snap()['code'])
    old=snap()['code'];command('expire');until(lambda:snap().get('code')!=old)
    report('manual and expired pairing codes rotate as six decimal digits')
    TOKEN=pair();until(lambda:len(snap().get('devices',[]))==1)
    assert snap()['devices'][0]['name']=='Reliability Test iPhone'
    report('pairing and snapshot device name')
    for i in range(4):assert upload('abandoned'+str(i)+'.bin')[0]==200
    assert upload('fifth.bin')[0]==429
    assert req('DELETE','/v1/pairing',token=TOKEN)[0]==200
    TOKEN=pair()
    status,u=upload('after-revoke.bin');assert status==200,(status,u)
    assert req('DELETE','/v1/uploads/'+u['id'],token=TOKEN)[0]==200
    report('four occupied upload slots released by token revocation and new pairing')
    for name in ['../x','x/y','x\\y','a:b','NUL','con.txt','COM1.dat','LPT².txt','CON .txt','a\0b','x?y','x*y','x|y','x<y','x>y','a"b','a\nb','trailing.','trailing ','x'*241]:
        status,_=upload(name);assert status==400,(name,status)
    status,_=upload('over.bin',size=4*1024**3+1);assert status==400
    report('20 invalid filenames and explicit 4 GiB limit')
    content=b'Concurrent upload proof\n'*1000
    status,u=upload('same.txt',content);assert status==200,(status,u);uid=u['id'];base='/v1/uploads/'+uid
    with cf.ThreadPoolExecutor(2) as pool:
        results=list(pool.map(lambda _:req('PUT',base,content,TOKEN,{'X-Offset':'0'}),range(2)))
    assert sorted(x[0] for x in results)==[200,409],results
    # Existing file must survive finalization; actual assigned name must remain stable.
    (DATA/'receive'/'same.txt').write_bytes(b'existing')
    with cf.ThreadPoolExecutor(4) as pool:
        results=list(pool.map(lambda _:req('POST',base+'/complete',token=TOKEN),range(4)))
    assert all(x[0]==200 for x in results),results
    assert len({json.dumps(x[1],sort_keys=True) for x in results})==1,results
    result=results[0][1];dest=DATA/'receive'/result['name'];assert dest.read_bytes()==content
    assert (DATA/'receive'/'same.txt').read_bytes()==b'existing'
    assert req('GET',base,token=TOKEN)[1]['state']=='completed'
    assert req('PUT',base,b'',TOKEN,{'X-Offset':str(len(content))})[0]==409
    assert req('DELETE',base,token=TOKEN)[0]==200 and dest.exists()
    import ctypes
    assert ctypes.windll.kernel32.GetFileAttributesW(str(dest))&2==0
    report('same-offset race, concurrent idempotent complete, no overwrite, completed delete preserves file')
    # Cancel and complete race may complete or cancel, but must never hang or lose a committed destination.
    for i in range(5):
        status,u=upload('race'+str(i)+'.bin',content);assert status==200;path='/v1/uploads/'+u['id']
        assert req('PUT',path,content,TOKEN,{'X-Offset':'0'})[0]==200
        with cf.ThreadPoolExecutor(2) as pool:
            a=pool.submit(req,'POST',path+'/complete',None,TOKEN);b=pool.submit(req,'DELETE',path,None,TOKEN)
            results=[a.result(),b.result()]
        assert results[0][0] in (200,404) and results[1][0] in (200,404),results
    report('five concurrent complete/cancel races')
    command('restart');until(lambda:snap().get('running') and snap().get('devices'))
    assert snap()['deviceId']==ID and snap()['fingerprint']==FP
    assert snap()['devices'][0]['name']=='Reliability Test iPhone'
    assert req('GET','/v1/files',token=TOKEN)[0]==200
    report('stop/start preserves certificate, deviceId, DPAPI token and device name')
    for i in range(40):assert req('GET','/v1/files',token=TOKEN)[0]==200
    until(lambda:snap().get('sessions',100)==0)
    report('40 poll connections reclaimed')
    sockets=[socket.create_connection(('127.0.0.1',43975)) for _ in range(20)]
    time.sleep(.4);assert snap()['sessions']<=16,snap()
    for c in sockets:c.close()
    until(lambda:snap().get('sessions',100)==0)
    report('16-session admission limit and raw handshake connection cleanup')
    c,r=stream();r.read(1024);until(lambda:snap()['outgoing'][0]['bytes']>0)
    command('cancel',FILE);until(lambda:snap()['outgoing'][0]['state']=='cancelled')
    assert req('GET','/v1/files/'+FILE+'/content',token=TOKEN)[0]==404
    c.close();until(lambda:snap().get('sessions',100)==0)
    report('download progress and GUI cancel terminate stream and reject later GET')
    # Restart process to obtain fresh ready outgoing queue; same credential identity remains.
    command('quit');assert proc.wait(timeout=10)==0
    proc=subprocess.Popen([str(ROOT/'windows/build/core-reliability-test.exe'),str(DATA)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    until(lambda:snap().get('outgoing') and snap()['outgoing'][0]['state']=='ready')
    FILE=snap()['outgoing'][0]['id'];c,r=stream();r.read(1024)
    command('forget');until(lambda:not snap().get('devices'))
    assert req('GET','/v1/files',token=TOKEN)[0]==401
    c.close();until(lambda:snap().get('sessions',100)==0)
    report('forget revokes token and interrupts active download')
    TOKEN=pair();c,r=stream();r.read(1024)
    t=time.monotonic();command('stop');until(lambda:snap().get('running') is False)
    elapsed=time.monotonic()-t
    print('Measured active-download stop seconds:',round(elapsed,3),flush=True)
    assert elapsed<5
    c.close();command('restart');until(lambda:snap().get('running'))
    assert req('GET','/v1/files',token=TOKEN)[0]==200
    report('active-download stop joins promptly and restart accepts persisted token')

    # Lose the client connection between chunks, then recover the authoritative offset.
    payload=bytes(range(256))*10240
    status,u=upload('续传🫧.bin',payload);assert status==200,(status,u)
    path='/v1/uploads/'+u['id'];chunk=1024*1024
    assert req('PUT',path,payload[:chunk],TOKEN,{'X-Offset':'0'})[0]==200
    state=req('GET',path,token=TOKEN)[1]
    assert state['offset']==chunk and state['size']==len(payload)
    status,mismatch=req('PUT',path,b'old offset',TOKEN,{'X-Offset':'0'})
    assert status==409 and mismatch['offset']==chunk
    assert req('POST',path+'/complete',token=TOKEN)[0]==409
    offset=state['offset']
    while offset<len(payload):
        block=payload[offset:offset+chunk]
        status,state=req('PUT',path,block,TOKEN,{'X-Offset':str(offset)})
        assert status==200 and state['offset']==offset+len(block),(status,state)
        offset=state['offset']
    status,done=req('POST',path+'/complete',token=TOKEN)
    assert status==200 and done['state']=='completed',(status,done)
    assert (DATA/'receive'/done['name']).read_bytes()==payload
    report('2.5 MiB Unicode upload resumes from GET offset across fresh TLS connections')

    status,u=upload('empty.bin',b'');assert status==200
    status,done=req('POST','/v1/uploads/'+u['id']+'/complete',token=TOKEN)
    assert status==200 and (DATA/'receive'/done['name']).stat().st_size==0
    status,u=upload('bad-sha.bin',b'good');assert status==200
    path='/v1/uploads/'+u['id']
    assert req('PUT',path,b'evil',TOKEN,{'X-Offset':'0'})[0]==200
    status,err=req('POST',path+'/complete',token=TOKEN)
    assert status==400 and err['error']=='HASH_MISMATCH'
    assert req('GET',path,token=TOKEN)[0]==404
    assert not (DATA/'receive'/'bad-sha.bin').exists()
    report('empty-file completion and incorrect SHA256 rejection without publishing file')

    meta=next(x for x in req('GET','/v1/files',token=TOKEN)[1]['files'] if x['id']==FILE)
    start=meta['size']-4097
    conn=http.client.HTTPSConnection('127.0.0.1',43975,context=CTX,timeout=15)
    conn.request('GET','/v1/files/'+FILE+'/content',headers={'Authorization':'Bearer '+TOKEN,'Range':'bytes='+str(start)+'-'})
    response=conn.getresponse()
    assert response.status==206
    assert response.getheader('Content-Range')=='bytes '+str(start)+'-'+str(meta['size']-1)+'/'+str(meta['size'])
    assert response.getheader('Content-Length')=='4097' and response.read()==b'X'*4097
    conn.close()
    assert req('GET','/v1/files/'+FILE+'/content',token=TOKEN,headers={'Range':'bytes='+str(meta['size'])+'-'})[0]==416
    report('Range 206 tail, exact Content-Range/length, and invalid-range 416')

    conn=http.client.HTTPSConnection('127.0.0.1',43975,context=CTX,timeout=15)
    conn.connect()
    assert hashlib.sha256(conn.sock.getpeercert(binary_form=True)).hexdigest()==FP
    conn.request('GET','/v1/files/'+FILE+'/content',headers={'Authorization':'Bearer '+TOKEN})
    response=conn.getresponse();assert response.status==200
    digest=hashlib.sha256();count=0
    while True:
        block=response.read(1024*1024)
        if not block:break
        count+=len(block);digest.update(block)
    conn.close()
    assert count==meta['size']==64*1024*1024 and digest.hexdigest()==meta['sha256']
    report('actual TLS leaf SHA256 and complete 64 MiB download SHA256 match')
    ack='/v1/files/'+FILE+'/received'
    assert req('POST',ack,{'sha256':'0'*64},TOKEN)[0]==400
    assert req('POST','/v1/files/'+'f'*32+'/received',{'sha256':meta['sha256']},TOKEN)[0]==404
    assert req('POST',ack,{'sha256':meta['sha256']},TOKEN)[0]==200
    assert req('POST',ack,{'sha256':meta['sha256']},TOKEN)[0]==200
    until(lambda:snap()['outgoing'][0]['state']=='completed')
    assert req('GET','/v1/files',token='invalid-token')[0]==401
    report('SHA256 acknowledgement, idempotent retry, missing ACK terminal 404 and revoked auth 401')
    command('quit');assert proc.wait(timeout=10)==0
    report('all HTTPS reliability checks passed; data '+str(DATA))
finally:
    if proc.poll() is None:proc.terminate();proc.wait(timeout=5)
