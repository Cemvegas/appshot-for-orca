import { setTimeout as wait } from 'node:timers/promises'
import assert from 'node:assert/strict'
import test from 'node:test'
import { EventEmitter } from 'node:events'
import fs from 'node:fs/promises'
import os from 'node:os'
import child from 'node:child_process'
import { syncBuiltinESMExports } from 'node:module'
import { dirname, join } from 'node:path'
import { mkdir, mkdtemp, readdir, rm, unlink } from 'node:fs/promises'
import { existsSync, mkdirSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs'

// Redirect both home lookups and all subprocess launches BEFORE loading the worker.
// A regression must never start real Swift code or write into the user's cache.
async function harness(t){
  const root=await mkdtemp(join(os.tmpdir(),'appshot-worker-'))
  const env=process.env
  process.env={...env,HOME:root}
  delete process.env.ORCA_PLUGIN_CHECK_PANELS
  delete process.env.ORCA_PLUGIN_TEST_ROOT
  const originalExec=child.execFile
  const disposers=[]
  t.after(async()=>{
    for(const dispose of disposers) dispose()
    process.env=env
    child.execFile=originalExec
    t.mock.restoreAll()
    syncBuiltinESMExports()
    await rm(root,{recursive:true,force:true})
  })
  t.mock.method(os,'userInfo',()=>({homedir:root}))
  t.mock.method(os,'homedir',()=>process.env.HOME)
  const calls=[]
  const listeners=[], timers=new Map()
  // A signal of zero only checks existence. Keep even these probes local.
  t.mock.method(process,'kill',(pid,signal)=>{
    assert.equal(signal,0)
    if(listeners.some(p=>p.pid===pid && !p.dead)) return true
    throw Object.assign(Error('No such process'),{code:'ESRCH'})
  })
  const session=join(root,'Library/Caches/local.pencere/session')
  let worker=1
  const preference=join(root,'Library/Application Support/local.pencere/shortcut-disabled')
  const hooks={}
  for(const [method,file] of [['readFile',session],['access',preference]]){
    const original=fs[method]
    t.mock.method(fs,method,(path,...args)=>{
      if(path===file) hooks[method]?.()
      return original(path,...args)
    })
  }
  function owner(){
    try { return readFileSync(session,'utf8') }
    catch(err){ if(err.code!=='ENOENT') throw err; return '' }
  }
  function menuDisable(){
    writeFileSync(preference,'')
    unlinkSync(session)
    listeners[0].emit('exit',0)
  }
  t.mock.method(globalThis,'setTimeout',(fn,delay)=>{
    if(delay===400) queueMicrotask(fn)
    else timers.set(fn,delay)
    return fn
  })
  t.mock.method(globalThis,'clearTimeout',fn=>timers.delete(fn))
  t.mock.method(child,'spawn',(path,args)=>{
    calls.push(args[0])
    assert.equal(args[0],'start')
    hooks.spawn?.()
    const proc=Object.assign(new EventEmitter(),{unref(){},kill(){this.emit('exit',0)}})
    proc.once('exit',()=>proc.dead=true)
    proc.pid=1000+listeners.length
    proc.worker=worker
    listeners.push(proc)
    queueMicrotask(()=>{
      proc.emit('spawn')
      hooks.beforeClaim?.()
      const claim=()=>{
        if(proc.dead) return
        if(existsSync(preference) || args[1]!==owner()) proc.emit('exit',0)
        else {
          const commit=()=>writeFileSync(session,String(proc.pid))
          if(hooks.insideClaim) hooks.insideClaim(commit)
          else commit()
        }
      }
      if(hooks.deferClaim) hooks.deferClaim(claim)
      else claim()
    })
    return proc
  })
  // Replace the entire function so promisify cannot use the original custom hook.
  const executor=id=>(path,args,...rest)=>{
    calls.push(path)
    const failure=path==='/usr/bin/swiftc' ? hooks.compile?.() : args[0]==='status' && hooks.status?.()
    if(failure) return rest.at(-1)(failure)
    if(path==='/usr/bin/swiftc') writeFileSync(args.at(-1),'fixture')
    else if(args[0]==='disable' || args[0]==='enable'){
      try {
        hooks.beforePreference?.()
        if(args[0]==='disable'){
          mkdirSync(dirname(preference),{recursive:true})
          writeFileSync(preference,'')
          if(existsSync(session)) unlinkSync(session)
        }else if(existsSync(preference)) unlinkSync(preference)
      }catch(err){ return rest.at(-1)(err) }
      return rest.at(-1)(null,{stdout:''})
    }else assert.equal(args[0],'status')
    const pid=owner()
    const running=listeners.some(p=>!p.dead && p.worker===id && String(p.pid)===pid)
    if(args[0]==='status') hooks.afterProbe?.()
    rest.at(-1)(null,{stdout:JSON.stringify({running})})
  }
  async function loadWorker(){
    child.execFile=executor(worker)
    syncBuiltinESMExports()
    const mod=await import('../src/worker.mjs?test='+encodeURIComponent(root)+'&worker='+worker)
    disposers.push(mod.deactivate)
    return mod
  }
  const {default:activate,deactivate}=await loadWorker()
  async function replacement(){
    worker++
    return mount(undefined,(await loadWorker()).default)
  }
  function mount(data={target:'current'},startWorker=activate){
    const panels={},commands={},events=[]
    let changed
    startWorker({
      settings:{get:async()=>data,onDidChange:fn=>changed=fn},
      panels:{post:(name,state)=>events.push({name,state}),handle:(name,fn)=>panels[name]=fn},
      commands:{register:(name,fn)=>commands[name]=fn},
      log(){}
    })
    return {panels,commands,changed,events}
  }
  return {root,calls,mount,listeners,timers,deactivate,preference,replacement,hooks,menuDisable,owner,session}
}

function tickRetry(timers,delay){
  assert.deepEqual([...timers.values()],[delay])
  const [retry]=timers.keys()
  timers.delete(retry)
  retry()
}

function failNextRead(hooks,method){
  hooks[method]=()=>{
    delete hooks[method]
    throw Object.assign(Error('Transient read error'),{code:'EIO'})
  }
}

for(const method of ['readFile','access']){
  test('startup recovery after initial '+method+' failure respects a new live owner',async t=>{
    const {mount,replacement,hooks,listeners,timers,owner}=await harness(t)
    failNextRead(hooks,method)
    const first=mount()
    await first.panels.status()
    const second=await replacement()
    assert.equal((await second.panels.status()).running,true)
    const pid=owner()
    tickRetry(timers,1000)
    await first.panels.status()
    assert.equal(owner(),pid)
    assert.equal(listeners.length,1)
    assert.equal(timers.size,0)
  })

  test('startup recovery after initial '+method+' failure replaces a dead PID',async t=>{
    const {mount,session,listeners,timers,hooks}=await harness(t)
    await mkdir(dirname(session),{recursive:true})
    writeFileSync(session,'999999')
    failNextRead(hooks,method)
    const {panels}=mount()
    assert.equal((await panels.status()).running,false)
    tickRetry(timers,1000)
    assert.equal((await panels.status()).running,true)
    assert.equal(listeners.length,1)
    assert.equal(timers.size,0)
  })
}

test('startup recovery reports a late claim after the last launch',async t=>{
  const {mount,hooks,listeners,timers}=await harness(t)
  const {panels,events}=mount()
  await panels.status()
  for(const delay of [1000,3000,10000]){
    listeners.at(-1).emit('exit',1)
    await panels.status()
    if(delay===10000) hooks.deferClaim=claim=>{
      hooks.afterProbe=()=>{
        delete hooks.afterProbe
        claim()
      }
    }
    tickRetry(timers,delay)
    assert.equal((await panels.status()).running,true)
  }
  assert.equal(events.at(-1).state.running,true)
  assert.equal(listeners.length,4)
  assert.equal(timers.size,0)
})

test('startup recovery never leaves a stalled child running behind Off',async t=>{
  const {mount,hooks,listeners,timers}=await harness(t)
  const {panels,events}=mount()
  hooks.deferClaim=()=>{}
  for(const delay of [1000,3000,10000]){
    await panels.status()
    tickRetry(timers,delay)
  }
  assert.equal((await panels.status()).running,false)
  assert.equal(events.at(-1).state.running,false)
  assert.equal(listeners.length,4)
  assert.ok(listeners.every(p=>p.dead))
  assert.equal(timers.size,0)
})

test('Orca offline checks and tests cannot affect the live shortcut',async t=>{
  const {root,calls,mount}=await harness(t)
  for(const key of ['ORCA_PLUGIN_TEST_ROOT','ORCA_PLUGIN_CHECK_PANELS','HOME']){
    process.env[key]=key==='HOME'?join(root,'orca-plugin-env-123/home'):root
    const {panels,commands,changed}=mount()
    changed()
    for(const fn of Object.values(panels)) assert.equal((await fn()).running,false)
    for(const fn of Object.values(commands)) await fn()
    delete process.env[key]
    assert.deepEqual(calls,[])
    assert.deepEqual(await readdir(root),[])
  }
})

test('empty settings never trigger a native action',async t=>{
  const {root,calls,mount}=await harness(t)
  const {panels}=mount({})
  for(const fn of Object.values(panels)) assert.match((await fn()).error,/settings unavailable/)
  assert.deepEqual(calls,[])
  assert.deepEqual(await readdir(root),[])
})

test('live status reuses the account cache and rebuilds a deleted helper',async t=>{
  const {root,calls,mount}=await harness(t)
  process.env.HOME=join(root,'other-home')
  const {panels}=mount()
  assert.equal((await panels.status()).running,true)
  const path=calls[1]
  assert.equal(path.startsWith(join(root,'Library/Caches/local.pencere/Pencere-')),true)
  await panels.status()
  await unlink(path)
  await panels.status()
  assert.deepEqual(calls,['/usr/bin/swiftc',path,'start',path,path,path,'/usr/bin/swiftc',path])
})

test('activation starts without a panel and concurrent requests reuse the listener',async t=>{
  const {mount,listeners}=await harness(t)
  const {panels,commands}=mount()
  assert.equal((await panels.status()).running,true)
  await Promise.all([commands.start(),panels.start(),panels.status()])
  assert.equal(listeners.length,1)
})

test('panel, command and menu disable survive worker restart until explicit enable',async t=>{
  const {mount,listeners,timers,preference}=await harness(t)
  for(const origin of ['panel','command','menu']){
    const {panels,commands}=mount()
    assert.equal((await panels.status()).running,true)
    if(origin==='menu'){
      await mkdir(dirname(preference),{recursive:true})
      writeFileSync(preference,'')
      listeners.at(-1).emit('exit',0)
    }else if(origin==='panel') await panels.stop()
    else await commands.stop()
    assert.equal((await panels.status()).running,false)
    assert.equal(timers.size,0)
    const reopened=mount()
    assert.equal((await reopened.panels.status()).running,false)
    assert.equal(await reopened.commands.start(),'Shortcut enabled')
    listeners.at(-1).emit('exit',1)
    await reopened.panels.status()
    assert.equal(timers.size,1)
  }
})

for(const control of ['panels','commands']){
  test(control+' disable waits for an in-flight replacement claim',async t=>{
    const {mount,replacement,hooks,owner,preference,timers}=await harness(t)
    const first=mount()
    assert.equal((await first.panels.status()).running,true)
    let finish
    const locked=new Promise(resolve=>{
      hooks.insideClaim=commit=>{
        // A native preference change must wait for the pending PID write.
        finish=()=>{ commit(); finish=undefined }
        hooks.beforePreference=()=>finish?.()
        resolve()
      }
    })
    const second=await replacement()
    await locked
    await first[control].stop()
    finish?.()
    assert.equal(owner(),'')
    assert.ok(existsSync(preference))
    assert.equal((await second.panels.status()).running,false)
    assert.equal(timers.size,0)
  })
}

test('rapid exits back off and stop after three retries until manual enable',async t=>{
  const {mount,listeners,timers,deactivate}=await harness(t)
  const {panels,events}=mount()
  await panels.status()
  for(const delay of [1000,3000,10000]){
    const count=listeners.length
    listeners.at(-1).emit('exit',1)
    assert.equal((await panels.status()).running,false)
    assert.deepEqual(events.at(-1),{name:"shortcut.changed",state:{running:false}})
    assert.equal(listeners.length,count)
    tickRetry(timers,delay)
    assert.equal((await panels.status()).running,true)
    assert.equal(events.at(-1).state.running,true)
    assert.equal(listeners.length,count+1)
  }
  listeners.at(-1).emit('exit',1)
  assert.equal((await panels.status()).running,false)
  assert.equal(timers.size,0)
  assert.equal((await panels.start()).running,true)
  listeners.at(-1).emit('exit',1)
  await panels.status()
  assert.equal(timers.size,1)
  await panels.stop()
  assert.equal(timers.size,0)
  await panels.start()
  listeners.at(-1).emit('exit',1)
  await panels.status()
  assert.equal(timers.size,1)
  deactivate()
  assert.equal(timers.size,0)
})

test('one stable minute resets the retry budget and closing cancels pending recovery',async t=>{
  const {mount,listeners,timers,deactivate}=await harness(t)
  let now=0
  t.mock.method(Date,'now',()=>now)
  const {panels}=mount()
  await panels.status()
  for(const delay of [1000,3000,10000]){
    listeners.at(-1).emit('exit',1)
    await panels.status()
    tickRetry(timers,delay)
    assert.equal((await panels.status()).running,true)
  }
  now+=60000
  listeners.at(-1).emit('exit',1)
  await panels.status()
  tickRetry(timers,1000)
  deactivate()
  await panels.status()
  assert.equal(listeners.length,4)
  assert.equal(timers.size,0)
})

test('a displaced worker leaves the replacement listener in charge',async t=>{
  const {mount,replacement,listeners,timers}=await harness(t)
  const first=mount()
  assert.equal((await first.panels.status()).running,true)
  const second=await replacement()
  assert.equal((await second.panels.status()).running,true)
  assert.equal(listeners.length,2)
  listeners[0].emit('exit',0)
  assert.equal((await first.panels.status()).running,false)
  assert.equal(timers.size,0)
  assert.equal((await second.panels.status()).running,true)
})

test('a takeover during backoff cancels the old recovery',async t=>{
  const {mount,replacement,listeners,timers}=await harness(t)
  const first=mount()
  await first.panels.status()
  listeners[0].emit('exit',1)
  await first.panels.status()
  const [retry]=timers.keys()
  const second=await replacement()
  assert.equal((await second.panels.status()).running,true)
  timers.delete(retry)
  retry()
  await first.panels.status()
  assert.equal(listeners.length,2)
  assert.equal((await second.panels.status()).running,true)
})

test('failed disable returns the current running state and allows another attempt',async t=>{
  const {mount,preference}=await harness(t)
  const {panels}=mount()
  assert.equal((await panels.status()).running,true)
  await mkdir(preference,{recursive:true})
  const result=await panels.stop()
  assert.match(result.error,/EISDIR/)
  assert.equal(result.running,true)
  await rm(preference,{recursive:true})
  assert.equal((await panels.stop()).running,false)
})


for(const stage of ['readFile','beforeClaim']){
  test('menu disable during takeover at '+stage+' prevents a new claim',async t=>{
    const {mount,replacement,listeners,timers,preference,hooks,menuDisable,owner}=await harness(t)
    const first=mount()
    assert.equal((await first.panels.status()).running,true)
    await mkdir(dirname(preference),{recursive:true})
    let reads=0
    hooks[stage]=()=>{
      if(stage==='readFile' && ++reads===1) return // initial automatic check
      delete hooks[stage]
      menuDisable()
    }
    const second=await replacement()
    assert.equal((await second.panels.status()).running,false)
    await first.panels.status()
    await second.panels.status()
    assert.equal(owner(),'')
    assert.equal(listeners.length,stage==='readFile'?1:2)
    assert.equal(timers.size,0)
    assert.equal((await second.panels.start()).running,true)
  })
}

for(const method of ['readFile','access']){
  test('one transient '+method+' failure on exit still schedules bounded recovery',async t=>{
    const {mount,listeners,timers,hooks}=await harness(t)
    const {panels}=mount()
    assert.equal((await panels.status()).running,true)
    failNextRead(hooks,method)
    listeners[0].emit('exit',1)
    assert.equal((await panels.status()).running,false)
    assert.equal(hooks[method],undefined)
    tickRetry(timers,1000)
    assert.equal((await panels.status()).running,true)
    assert.equal(listeners.length,2)
    assert.equal(timers.size,0)
  })
}

test('persistent preference read errors exhaust the same retry budget without launching',async t=>{
  const {mount,listeners,timers,hooks}=await harness(t)
  const {panels}=mount()
  assert.equal((await panels.status()).running,true)
  hooks.access=()=>{throw Object.assign(Error('Preference unavailable'),{code:'EIO'})}
  listeners[0].emit('exit',1)
  for(const delay of [1000,3000,10000]){
    assert.equal((await panels.status()).running,false)
    tickRetry(timers,delay)
  }
  assert.equal((await panels.status()).running,false)
  assert.equal(timers.size,0)
  assert.equal(listeners.length,1)
  delete hooks.access
  assert.equal((await panels.start()).running,true)
})


for(const failure of ['compile','spawn']){
  test('takeover during backoff after the first '+failure+' failure is respected',async t=>{
    const {mount,replacement,hooks,listeners,timers,owner}=await harness(t)
    hooks[failure]=()=>{
      delete hooks[failure]
      if(failure==='spawn') throw Error('Spawn failed')
      return Error('Compile failed')
    }
    const first=mount()
    assert.equal((await first.panels.status()).running,false)
    assert.deepEqual([...timers.values()],[1000])
    const second=await replacement()
    assert.equal((await second.panels.status()).running,true)
    const pid=owner()
    const [retry]=timers.keys()
    timers.delete(retry)
    retry()
    await first.panels.status()
    assert.equal(owner(),pid)
    assert.equal(listeners.length,1)
    assert.equal(timers.size,0)
    assert.equal((await second.panels.status()).running,true)
  })
}

for(const persistent of [false,true]){
  test('last recovery keeps Disable available after '+(persistent?'repeated status failures':'one status timeout'),async t=>{
    const {mount,hooks,listeners,timers}=await harness(t)
    const {panels,events}=mount()
    assert.equal((await panels.status()).running,true)
    let failures=0
    for(const delay of [1000,3000,10000]){
      listeners.at(-1).emit('exit',1)
      assert.equal((await panels.status()).running,false)
      assert.deepEqual([...timers.values()],[delay])
      if(delay===10000){
        hooks.beforeClaim=()=>{
          hooks.status=()=>{
            failures++
            if(!persistent) delete hooks.status
            return Object.assign(Error('Status timeout'),{code:'ETIMEDOUT'})
          }
        }
      }
      const [retry]=timers.keys()
      timers.delete(retry)
      retry()
      await panels.status()
    }
    assert.ok(failures>0)
    assert.equal(listeners.length,4)
    assert.equal(listeners.at(-1).dead,undefined)
    assert.equal(events.at(-1).state.running,persistent?null:true)
    assert.equal(timers.size,0)
    delete hooks.status
    assert.equal((await panels.stop()).running,false)
    assert.equal(listeners.at(-1).dead,true)
  })
}

test('status returns only a valid last capture, independently of notification settings and diagnostics',async t=>{
  const {mount,session}=await harness(t)
  const {panels}=mount({notifications:'off'})
  const file=join(dirname(session),'last-capture.json')
  await mkdir(dirname(session),{recursive:true})
  writeFileSync(join(dirname(session),'last-result'),'attached')
  assert.equal((await panels.status()).lastCapture,null)
  const latest={outcome:'unconfirmed',timestamp:1760000001250}
  writeFileSync(file,JSON.stringify(latest))
  assert.deepEqual((await panels.status()).lastCapture,latest)
  for(const invalid of ['attached','{',null,{outcome:'copied'},{...latest,outcome:'private message'},
    {...latest,title:'private title'},{...latest,timestamp:'today'},{...latest,timestamp:-1},
    {...latest,timestamp:1e30}]){
    writeFileSync(file,JSON.stringify(invalid))
    assert.equal((await panels.status()).lastCapture,null)
  }
  await unlink(file)
  await mkdir(file)
  assert.equal((await panels.status()).lastCapture,null)
})

test('an open panel gets the latest replacement while muted without launching a status process',async t=>{
  const {mount,session,calls}=await harness(t)
  const {panels,events}=mount({notifications:'errors'})
  await panels.status()
  const initialCalls=[...calls]
  const file=join(dirname(session),'last-capture.json')
  const latest={outcome:'copied',timestamp:1760000001250}
  writeFileSync(file,JSON.stringify({outcome:'attached',timestamp:1760000000000}))
  writeFileSync(file+'.tmp',JSON.stringify(latest))
  await fs.rename(file+'.tmp',file)
  for(let i=0;i<30 && events.at(-1)?.state?.outcome!=='copied';i++) await wait(100)
  assert.deepEqual(events.at(-1),{name:'capture.changed',state:latest})
  assert.deepEqual(calls,initialCalls)
})

test('notification changes reach the running helper and survive a fresh worker cache',async t=>{
  const {mount,session,calls,deactivate}=await harness(t)
  const file=join(dirname(session),'settings.json')
  const settings={target:'copy',shortcut:'alternate',text:true}
  const helperSettings=()=>JSON.parse(readFileSync(file,'utf8'))
  const {panels,changed}=mount(settings)
  assert.equal((await panels.status()).running,true)
  assert.deepEqual(helperSettings(),settings)
  const initialCalls=[...calls]
  for(const mode of ['errors','all','off']){
    settings.notifications=mode
    changed()
    // A status request itself rewrites settings. Wait for the change event alone.
    for(let i=0;i<50 && helperSettings().notifications!==mode;i++) await wait(10)
    assert.deepEqual(helperSettings(),settings)
    assert.deepEqual(calls,initialCalls)
  }
  deactivate()
  await unlink(file)
  const restarted=mount({...settings})
  assert.equal((await restarted.panels.status()).running,true)
  assert.deepEqual(helperSettings(),{target:'copy',shortcut:'alternate',text:true,notifications:'off'})
})
