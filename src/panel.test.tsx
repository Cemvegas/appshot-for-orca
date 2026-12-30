import {assert, mockHost,mount,test} from 'orca/testing'
import * as panel from './panel'
test('shows worker startup on open, stays off after manual stop, and restarts on Enable',async()=>{
 let running=true
 const host=mockHost({requests:{
   status:()=>({running,screen:true,ax:true,post:true}),
   start:()=>{running=true;return {running}},
   stop:()=>{running=false;return {running}}
 }})
 const view=await mount(panel,{host})
 assert.ok(view.find({text:"AppShot for Orca"}))
 assert.ok(view.find({text:"Test capture"}))
 assert.equal(view.find({role:'status'})?.text,'On')
 assert.ok(!view.find({text:'Request permissions'}))
 await view.press({text:'Disable shortcut'})
 assert.equal(view.find({role:'status'})?.text,'Off')
 assert.deepEqual(view.errors,[])
 await view.unmount()
 // Reopening the panel must respect the worker's Off state.
 const reopened=await mount(panel,{host})
 assert.equal(reopened.find({role:'status'})?.text,'Off')
 assert.ok(reopened.find({text:'Enable shortcut'}))
 await reopened.press({text:'Enable shortcut'})
 assert.equal(reopened.find({role:'status'})?.text,'On')
 await reopened.press({text:'Disable shortcut'})
 assert.equal(reopened.find({role:'status'})?.text,'Off')
 assert.deepEqual(reopened.errors,[])
 await reopened.unmount()
})

test('disable stays available when saving the preference fails',async()=>{
 let attempts=0
 const host=mockHost({requests:{
   status:()=>({running:true}),
   stop:()=>++attempts===1 ? {error:'Cannot save preference'} : {running:false}
 }})
 const view=await mount(panel,{host})
 await view.press({text:'Disable shortcut'})
 assert.equal(view.find({role:'status'})?.text,'On')
 assert.ok(view.find({text:'Cannot save preference'}))
 await view.press({text:'Disable shortcut'})
 assert.equal(view.find({role:'status'})?.text,'Off')
 assert.deepEqual(view.errors,[])
 await view.unmount()
})

test('an unconfirmed listener can still be disabled after a status timeout',async()=>{
 const host=mockHost({requests:{
   status:()=>({running:null,error:'Status timeout'}),
   stop:()=>({running:false})
 }})
 const view=await mount(panel,{host})
 assert.equal(view.find({role:'status'})?.text,'Unknown')
 assert.ok(view.find({text:'Enable shortcut'}))
 await view.press({text:'Disable shortcut'})
 assert.equal(view.find({role:'status'})?.text,'Off')
 assert.deepEqual(view.errors,[])
 await view.unmount()
})
