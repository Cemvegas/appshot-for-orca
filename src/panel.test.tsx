import {assert, mockHost,mount,test} from 'orca/testing'
import * as panel from './panel'
test('starts, updates the permission indicator and stops',async()=>{
 const host=mockHost({requests:{status:()=>({running:false,screen:true,ax:false}),start:()=>({running:true,screen:true,ax:true,post:true}),stop:()=>({running:false})}})
 const view=await mount(panel,{host})
 assert.ok(view.find({text:"AppShot for Orca"}))
 assert.ok(view.find({text:"Test capture"}))
 assert.ok(view.find({text:'Request permissions'}))
 await view.press({text:'Enable shortcut'})
 assert.equal(view.find({role:'status'})?.text,'On')
 assert.ok(!view.find({text:'Request permissions'}))
 await view.press({text:'Disable shortcut'})
 assert.equal(view.find({role:'status'})?.text,'Off')
 assert.deepEqual(view.errors,[])
 await view.unmount()
})
