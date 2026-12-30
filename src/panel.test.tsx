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

test('Last capture is empty without a timestamp, refreshes and reopens while notifications are off',async()=>{
 let lastCapture:{outcome:string,timestamp?:number} | null=null
 const host=mockHost({settings:{notifications:'off'},requests:{
   status:()=>({running:true,lastCapture})
 }})
 const view=await mount(panel,{host})
 assert.ok(view.find({text:'Last capture'}))
 assert.ok(view.find({text:'No capture recorded'}))
 lastCapture={outcome:'attached'}
 await view.press({text:'Refresh'})
 assert.ok(view.find({text:'No capture recorded'}))
 for(const invalid of [
   {outcome:['attached'],timestamp:1760000001250},
   {outcome:'attached',timestamp:1760000001250,title:'private title'}
 ]){
   await view.post('capture.changed',invalid)
   assert.ok(view.find({text:'No capture recorded'}))
 }
 lastCapture={outcome:'attached',timestamp:1760000001250}
 await view.press({text:'Refresh'})
 assert.ok(view.find({text:/Screenshot attached · .*2025.*\d+:\d\d/}))
 await view.unmount()
 const reopened=await mount(panel,{host})
 assert.ok(reopened.find({text:/Screenshot attached · .*2025.*\d+:\d\d/}))
 assert.deepEqual(reopened.errors,[])
 await reopened.unmount()
})

test('an open panel shows each new result and keeps it across shortcut and sample actions',async()=>{
 const host=mockHost({settings:{notifications:'errors'},requests:{
   status:{running:true,screen:true},test:{running:true,note:'Sample succeeded'}
 }})
 const view=await mount(panel,{host})
 let timestamp=1760000000000
 for(const [outcome,label] of [
   ['copied','Screenshot copied'],
   ['deliveryFailed','Couldn’t attach screenshot'],
   ['unconfirmed','Check the draft before pasting again'],
   ['clipboardChanged','Clipboard changed'],
   ['operationFailed','Capture failed'],
   ['permissionRequired','Permission required']
 ]){
   await view.post('capture.changed',{outcome,timestamp:++timestamp})
   assert.ok(!view.find({text:/⌘V/}), 'The panel cannot verify what is on the clipboard')
   assert.ok(view.find({text:new RegExp(label+'.* · ')}))
 }
 await view.post('shortcut.changed',{running:false})
 await view.press({text:'Test capture'})
 assert.ok(view.find({text:/Permission required · /}))
 assert.ok(!view.find({text:/Screenshot copied/}))
 assert.deepEqual(view.errors,[])
 await view.unmount()
})

test('a slow refresh cannot erase a newer live capture',async()=>{
 let duringRefresh:(()=>void)|undefined
 const host=mockHost({requests:{status:()=>{
   duringRefresh?.()
   return {running:true,lastCapture:null}
 }}})
 const view=await mount(panel,{host})
 let update:Promise<void>|undefined
 duringRefresh=()=>{update=view.post('capture.changed',{outcome:'attached',timestamp:1760000001250})}
 await view.press({text:'Refresh'})
 await update
 assert.ok(view.find({text:/Screenshot attached · /}))
 assert.deepEqual(view.errors,[])
 await view.unmount()
})

test('Notifications defaults to All and remembers each selection across panel openings',async()=>{
 const host=mockHost({settings:{target:'copy',text:true},requests:{status:{running:false}}})
 const control={label:'Notifications'}
 let view=await mount(panel,{host})
 assert.equal(view.valueOf(control),'all')
 assert.deepEqual(view.find(control)?.props.options,[
   {value:'all',label:'All'},{value:'errors',label:'Errors only'},{value:'off',label:'Off'}
 ])
 for(const mode of ['errors','off','all']){
   await view.select(control,mode)
   assert.equal(view.valueOf(control),mode)
   assert.equal(host.data().settings.notifications,mode)
   assert.deepEqual(view.errors,[])
   await view.unmount()
   view=await mount(panel,{host})
   assert.equal(view.valueOf(control),mode)
   assert.equal(view.valueOf({label:'Chat destination'}),'copy')
   assert.equal(view.valueOf({label:'Preview window text'}),true)
   assert.equal(view.find({role:'status'})?.text,'Off')
 }
 await view.unmount()
})

test('an unknown saved Notifications value displays All',async()=>{
 const host=mockHost({settings:{notifications:'legacy'},requests:{status:{running:true}}})
 const view=await mount(panel,{host})
 assert.equal(view.valueOf({label:'Notifications'}),'all')
 assert.deepEqual(view.errors,[])
 await view.unmount()
})
