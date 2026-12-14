import { execFile, spawn } from 'node:child_process'
import { promisify } from 'node:util'
import { createHash } from 'node:crypto'
import { mkdir, readFile, writeFile, rename, access, rm } from 'node:fs/promises'
import { join } from 'node:path'
import { homedir } from 'node:os'
import { fileURLToPath } from 'node:url'
const run = promisify(execFile)
const dir = join(homedir(),'Library','Caches','local.pencere')
const source = fileURLToPath(new URL('../native/Pencere.swift',import.meta.url))
let build
async function prepare(){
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
async function binary(){
  try { return await (build ??= prepare()) } catch(err) { build=undefined;throw err }
}
export default function activate(orca) {
  async function save(){
    const data=await orca.settings.get()
    // Offline panel checks supply no preferences. Keep the live listener settings intact.
    if (!Object.keys(data).length) return
    await mkdir(dir,{recursive:true,mode:0o700})
    const temp=join(dir,'settings-'+process.pid+'.tmp')
    await writeFile(temp,JSON.stringify(data),{mode:0o600})
    await rename(temp,join(dir,'settings.json'))
  }
  let pending=Promise.resolve()
  function sync(){ return pending=pending.catch(()=>{}).then(save) }
  orca.settings.onDidChange(()=>void sync().catch(e=>orca.log(e.message)))
  async function action(name){
    if(process.platform!=='darwin') throw Error('AppShot requires macOS.')
    await sync()
    const path=await binary()
    if(name==='stop') await rm(join(dir,'session'),{force:true})
    // Keep recent chat and capture series in the listener when the picker is opened from Orca.
    const listener = name==='pick' && JSON.parse((await run(path,['status'])).stdout).running
    if(listener){
      const pid=await readFile(join(dir,'session'),'utf8')
      const temp=join(dir,'pick-'+process.pid+'.tmp')
      await writeFile(temp,pid,{mode:0o600})
      await rename(temp,join(dir,'pick-request'))
    }else if(name==='start'||name==='pick'){
      const child=spawn(path,[name,source],{stdio:'ignore',detached:true})
      await new Promise((resolve,reject)=>{child.once('error',reject);child.once('spawn',resolve)})
      child.unref()
      await new Promise(resolve=>setTimeout(resolve,400))
    }
    if(name==='stop') await new Promise(resolve=>setTimeout(resolve,400))
    const {stdout}=await run(path,['status'])
    const state=JSON.parse(stdout)
    orca.log('AppShot for Orca '+name+' running='+state.running)
    return state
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
        if(name==='permissions'||name==='test'){
          const {stdout}=await run(await binary(),[name],{timeout:18000})
          orca.log(stdout.trim())
          return {...await action('status'),note:stdout.trim()}
        }
        return await action(name)
      }catch(err){orca.log(String(err)); return {error:String(err.message).slice(0,260)}}
    })
  }
}
