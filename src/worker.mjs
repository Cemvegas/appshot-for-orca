import { execFile, spawn } from 'node:child_process'
import { promisify } from 'node:util'
import { createHash } from 'node:crypto'
import { mkdir, readFile, writeFile, rename, access, rm } from 'node:fs/promises'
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
export default function activate(orca) {
  // Orca mounts the real worker for offline checks, then deletes its temporary HOME.
  // Never launch native code there: Swift would still see the user's live session.
  const offline = process.env.ORCA_PLUGIN_TEST_ROOT !== undefined ||
    process.env.ORCA_PLUGIN_CHECK_PANELS !== undefined || /\/orca-plugin-env-[^/]+\/home\/?$/.test(homedir())
  const dir = offline ? null : join(userInfo().homedir,'Library','Caches','local.pencere')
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
  function action(name){ return enqueue(()=>perform(name)) }
  async function status(path){
    const {stdout}=await run(path,['status',source])
    return JSON.parse(stdout)
  }
  async function perform(name){
    if (!dir) return {running:false,screen:false,ax:false,post:false}
    if(process.platform!=='darwin') throw Error('AppShot requires macOS.')
    if (!await save()) throw Error('AppShot settings unavailable.')
    // The cache can disappear while this worker is alive. Recheck on each action.
    const path=await binary(dir)
    let note
    if(name==='permissions'||name==='test'){
      const {stdout}=await run(path,[name],{timeout:18000})
      note=stdout.trim()
      orca.log(note)
    }
    if(name==='stop') await rm(join(dir,'session'),{force:true})
    // Keep recent chat and capture series in the listener when the picker is opened from Orca.
    const listener = name==='pick' && (await status(path)).running
    if(listener){
      const pid=await readFile(join(dir,'session'),'utf8')
      const temp=join(dir,'pick-'+process.pid+'.tmp')
      await writeFile(temp,pid,{mode:0o600})
      await rename(temp,join(dir,'pick-request'))
    }else if(name==='start'||name==='pick'){
      const child=spawn(path,[name,source],{stdio:'ignore'})
      await new Promise((resolve,reject)=>{child.once('error',reject);child.once('spawn',resolve)})
      child.unref()
      await new Promise(resolve=>setTimeout(resolve,400))
    }
    if(name==='stop') await new Promise(resolve=>setTimeout(resolve,400))
    const state=await status(path)
    orca.log('AppShot for Orca '+name+' running='+state.running)
    return note ? {...state,note} : state
  }
  for(const name of ['start','pick','stop']){
    orca.commands.register(name,async()=>{
      const s=await action(name)
      return name==='pick'?'Choose a window on your Mac.':s.running?'Shortcut enabled':'Shortcut disabled'
    })
  }
  for(const name of ['start','stop','pick','status','permissions','test']){
    orca.panels.handle(name,async()=>{
      try{
        return await action(name)
      }catch(err){orca.log(String(err)); return {error:String(err.message).slice(0,260)}}
    })
  }
}
