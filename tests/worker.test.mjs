import assert from 'node:assert/strict'
import test from 'node:test'
import os from 'node:os'
import child from 'node:child_process'
import { syncBuiltinESMExports } from 'node:module'
import { join } from 'node:path'
import { mkdtemp, readdir, rm, unlink } from 'node:fs/promises'
import { writeFileSync } from 'node:fs'

// Redirect both home lookups and all subprocess launches BEFORE loading the worker.
// A regression must never start real Swift code or write into the user's cache.
async function harness(t){
  const root=await mkdtemp(join(os.tmpdir(),'appshot-worker-'))
  const env=process.env
  process.env={...env,HOME:root}
  delete process.env.ORCA_PLUGIN_CHECK_PANELS
  delete process.env.ORCA_PLUGIN_TEST_ROOT
  const originalExec=child.execFile
  t.after(async()=>{
    process.env=env
    child.execFile=originalExec
    t.mock.restoreAll()
    syncBuiltinESMExports()
    await rm(root,{recursive:true,force:true})
  })
  t.mock.method(os,'userInfo',()=>({homedir:root}))
  t.mock.method(os,'homedir',()=>process.env.HOME)
  const calls=[]
  t.mock.method(child,'spawn',()=>{calls.push('spawn');throw Error('Unexpected launch')})
  // Replace the entire function so promisify cannot use the original custom hook.
  child.execFile=(path,args,...rest)=>{
    calls.push(path)
    if(path==='/usr/bin/swiftc') writeFileSync(args.at(-1),'fixture')
    rest.at(-1)(null,{stdout:'{"running":false}'})
  }
  syncBuiltinESMExports()
  const {default:activate}=await import('../src/worker.mjs?test='+encodeURIComponent(root))
  function mount(data={target:'current'}){
    const panels={},commands={}
    let changed
    activate({
      settings:{get:async()=>data,onDidChange:fn=>changed=fn},
      panels:{handle:(name,fn)=>panels[name]=fn},
      commands:{register:(name,fn)=>commands[name]=fn},
      log(){}
    })
    return {panels,commands,changed}
  }
  return {root,calls,mount}
}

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
  assert.equal((await panels.status()).running,false)
  const path=calls[1]
  assert.equal(path.startsWith(join(root,'Library/Caches/local.pencere/Pencere-')),true)
  await panels.status()
  await unlink(path)
  await panels.status()
  assert.deepEqual(calls,['/usr/bin/swiftc',path,path,'/usr/bin/swiftc',path])
})
