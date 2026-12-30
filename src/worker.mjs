import { execFile, spawn } from 'node:child_process'
import { promisify } from 'node:util'
import { createHash } from 'node:crypto'
import { watchFile, unwatchFile } from 'node:fs'
import { mkdir, readFile, writeFile, rename, access } from 'node:fs/promises'
import { join } from 'node:path'
import { homedir, userInfo } from 'node:os'
import { fileURLToPath } from 'node:url'
const run = promisify(execFile)
const source = fileURLToPath(new URL('../native/Pencere.swift',import.meta.url))
async function binary(dir){
  const hash = createHash('sha256').update(await readFile(source)).digest('hex').slice(0,16)
  const path = join(dir,'Pencere-'+hash)
  await mkdir(dir,{recursive:true,mode:0o700})
  try { await access(path) } catch {
    const temp = path+'.'+process.pid
    await run('/usr/bin/swiftc',['-swift-version','5',source,'-o',temp],{timeout:115000})
    await rename(temp,path)
  }
  return path
}
let shutdown
export function deactivate(){ shutdown?.() }

// Without a startup snapshot we cannot assume that the PID predates us.
// Signal 0 checks existence without stopping or disturbing a live owner.
function isDeadOwner(pid){
  const id=Number(pid)
  if(!Number.isInteger(id) || id<=1 || id>2147483647) return false
  try { process.kill(id,0); return false }
  catch(err){ return err.code==='ESRCH' }
}

const outcomes=new Set(['attached','copied','deliveryFailed','unconfirmed','clipboardChanged',
  'operationFailed','permissionRequired'])
async function lastCapture(file){
  if(!file) return null
  try{
    const value=JSON.parse(await readFile(file,'utf8'))
    const {outcome,timestamp}=value
    if(Object.keys(value).length===2 && outcomes.has(outcome) &&
      Number.isSafeInteger(timestamp) && timestamp>0 && timestamp<=Date.now()) return {outcome,timestamp}
  }catch{} // Missing, unreadable or invalid. Never infer a time from last-result.
  return null
}

const off={running:false,screen:false,ax:false,post:false}
async function status(path){
  const {stdout}=await run(path,['status',source],{timeout:10000})
  return JSON.parse(stdout)
}
async function waitForSpawn(child){
  await new Promise((resolve,reject)=>{
    child.once('error',reject)
    child.once('spawn',resolve)
  })
  child.unref()
  await new Promise(resolve=>setTimeout(resolve,400))
}

// The worker serializes decisions about its child. Disk reads are hints only:
// ListenerSession makes the final decision under the cross-process lock.
function shortcutLifecycle({orca,dir,library,enqueue,prepare}){
  const disabled=library && join(library,'Application Support','local.pencere','shortcut-disabled')
  async function isDisabled(){
    try { await access(disabled); return true }
    catch(err){ if(err.code==='ENOENT') return false; throw err }
  }
  async function launchStatus(path){
    // Retry a failed probe once, without launching another process.
    try { return await status(path) }
    catch(err){
      if(closed) throw err
      orca.log(err.message)
      return status(path)
    }
  }
  const delays=[1000,3000,10000]
  let closed=false, listener, timer, retries=0
  // Remember the incumbent before even compiling. A retry may replace that
  // PID, but never one that arrived while we were waiting for a new attempt.
  let previousOwner, childPID
  async function owner(){
    try { return await readFile(join(dir,'session'),'utf8') }
    catch(err){ if(err.code==='ENOENT') return ''; throw err }
  }
  function displaced(pid){
    return pid && pid!==childPID && pid!==previousOwner
  }
  function resetRecovery(){
    clearTimeout(timer)
    timer=undefined
    retries=0
  }
  function terminateListener(){
    const child=listener
    listener=undefined
    child?.kill()
  }
  async function confirmLaunch(path){
    const child=listener
    const state=await launchStatus(path)
    if(state.running || !child) return state
    // A successful spawn can precede the native claim. Even the last launch
    // gets its own bounded readiness check, independent of the restart budget.
    for(let i=0;i<10 && child===listener && !closed;i++){
      const pid=await owner()
      if(pid===childPID || displaced(pid) || await isDisabled()) break
      if(child.exitCode!=null || child.signalCode) return state
      await new Promise(resolve=>setTimeout(resolve,400))
    }
    if(closed || child!==listener) return state
    const final=await launchStatus(path)
    if(!final.running && child===listener) terminateListener()
    return final
  }
  function close(){
    closed=true
    resetRecovery()
    terminateListener()
  }
  function publish(state){
    if(!closed) orca.panels.post?.('shortcut.changed',state)
  }
  function recover(){
    if(closed || timer || retries>=delays.length) return
    const scheduled=setTimeout(()=>{
      void enqueue(async()=>{
        if(timer!==scheduled || closed) return
        timer=undefined
        await start('retry')
      }).catch(e=>orca.log(e.message))
    },delays[retries++])
    timer=scheduled
    timer.unref?.()
  }
  async function recoverIfNeeded(){
    if(closed) return
    try {
      if(displaced(await owner()) || await isDisabled()) return resetRecovery()
    }catch(err){
      // A read failure consumes the same bounded budget as a failed launch.
      orca.log(err.message)
    }
    recover()
  }
  async function launch(path,pid){
    previousOwner=pid
    terminateListener()
    const child=spawn(path,['start',pid,source],{stdio:'ignore'})
    listener=child
    if(child.pid) childPID=String(child.pid)
    const started=Date.now()
    child.once('exit',()=>{
      void enqueue(async()=>{
        if(closed || child!==listener) return
        listener=undefined
        publish({running:false})
        if(Date.now()-started>=60000) retries=0
        await recoverIfNeeded()
      }).catch(e=>orca.log(e.message))
    })
    try { await waitForSpawn(child) }
    catch(err){
      if(listener===child) listener=undefined
      throw err
    }
    const state=await confirmLaunch(path)
    if(state.running) previousOwner=undefined
    else await recoverIfNeeded()
    return state
  }
  async function start(reason){
    if(closed || !dir) return off
    const manual=reason==='enable'
    try {
      if(!manual && await isDisabled()) return off
      const initialOwner=await owner()
      if(reason!=='retry') previousOwner=initialOwner
      else if(displaced(initialOwner)){
        // If the first snapshot failed, only adopt a provably dead PID.
        if(previousOwner!==undefined || childPID!==undefined || !isDeadOwner(initialOwner)) return off
        previousOwner=initialOwner
      }
      const path=await prepare()
      if(closed) return off
      if(manual){
        await run(path,['enable'],{timeout:10000})
        resetRecovery()
      }
      let state=await status(path)
      if(!state.running && !closed){
        const pid=await owner()
        if(!displaced(pid) && !await isDisabled() && !closed) state=await launch(path,pid)
      }
      publish(state)
      return state
    }catch(err){
      if(manual){
        await recoverIfNeeded()
        throw err
      }
      orca.log(err.message)
      publish({running:listener ? null : false,error:String(err.message).slice(0,260)})
      recover()
    }
  }
  async function stop(){
    const path=await prepare()
    if(closed) return off
    // Until the persistent change succeeds, keep the child and retry budget.
    await run(path,['disable'],{timeout:10000})
    resetRecovery()
    terminateListener()
    publish({running:false})
    return status(path)
  }
  return {
    activate:()=>start('activate'),
    enable:()=>start('enable'),
    disable:stop,
    close,
    get closed(){ return closed }
  }
}

export default function activate(orca) {
  deactivate()
  // Orca mounts the real worker for offline checks, then deletes its temporary HOME.
  // Never launch native code there: Swift would still see the user's live session.
  const offline = process.env.ORCA_PLUGIN_TEST_ROOT !== undefined ||
    process.env.ORCA_PLUGIN_CHECK_PANELS !== undefined || /\/orca-plugin-env-[^/]+\/home\/?$/.test(homedir())
  const library = offline ? null : join(userInfo().homedir,'Library')
  const dir = library && join(library,'Caches','local.pencere')
  const captureFile=dir && join(dir,'last-capture.json')
  async function save(){
    if (!dir) return
    const data=await orca.settings.get()
    if (!Object.keys(data).length) return
    await mkdir(dir,{recursive:true,mode:0o700})
    const temp=join(dir,'settings-'+process.pid+'.tmp')
    await writeFile(temp,JSON.stringify(data),{mode:0o600})
    await rename(temp,join(dir,'settings.json'))
    return true
  }
  let pending=Promise.resolve()
  function enqueue(task){ return pending=pending.catch(()=>{}).then(task) }
  orca.settings.onDidChange(()=>void enqueue(save).catch(e=>orca.log(e.message)))
  async function prepare(){
    if(process.platform!=='darwin') throw Error('AppShot requires macOS.')
    if(!await save()) throw Error('AppShot settings unavailable.')
    // The cache can disappear while this worker is alive.
    return binary(dir)
  }
  const shortcut=shortcutLifecycle({orca,dir,library,enqueue,prepare})
  // Follow the path across atomic replacements, including a recreated cache.
  // A stat once a second never wakes Swift or delays shortcut actions.
  async function captureChanged(current,previous){
    if(!current.nlink && !previous.nlink) return
    const result=await lastCapture(captureFile)
    if(!shortcut.closed) orca.panels.post?.('capture.changed',result)
  }
  if(captureFile) watchFile(captureFile,{persistent:false,interval:1000},captureChanged)
  shutdown=()=>{
    if(captureFile) unwatchFile(captureFile,captureChanged)
    shortcut.close()
  }
  function action(name){
    return enqueue(async()=>{
      if(!dir || shortcut.closed) return off
      if(name==='start') return shortcut.enable()
      if(name==='stop') return shortcut.disable()
      const path=await prepare()
      if(shortcut.closed) return off
      let note
      if(name==='permissions'||name==='test'){
        const {stdout}=await run(path,[name],{timeout:18000})
        note=stdout.trim()
        orca.log(note)
      }
      const state=await status(path)
      if(shortcut.closed) return off
      if(name==='pick' && state.running){
        const pid=await readFile(join(dir,'session'),'utf8')
        const temp=join(dir,'pick-'+process.pid+'.tmp')
        await writeFile(temp,pid,{mode:0o600})
        await rename(temp,join(dir,'pick-request'))
      }else if(name==='pick'){
        await waitForSpawn(spawn(path,['pick',source],{stdio:'ignore'}))
      }
      return note ? {...state,note} : state
    })
  }
  if(dir) void enqueue(shortcut.activate).catch(e=>orca.log(e.message))
  for(const name of ['start','pick','stop']){
    orca.commands.register(name,async()=>{
      const s=await action(name)
      return name==='pick'?'Choose a window on your Mac.':s.running?'Shortcut enabled':'Shortcut disabled'
    })
  }
  for(const name of ['start','stop','pick','status','permissions','test']){
    orca.panels.handle(name,async()=>{
      let result
      try{
        result=await action(name)
      }catch(err){
        orca.log(String(err))
        const state=name==='stop' ? await action('status').catch(()=>({})) : {running:null}
        result={...state,error:String(err.message).slice(0,260)}
      }
      return name==='status' ? {...result,lastCapture:await lastCapture(captureFile)} : result
    })
  }
}
