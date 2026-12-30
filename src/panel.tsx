import { atom, Badge, Button, Heading, plugin, read, Row, set, Stack, Text, settings, Separator, Switch, Select, type PanelContext } from 'orca'

const captureLabels={
  attached:'Screenshot attached',
  copied:'Screenshot copied',
  deliveryFailed:'Couldn’t attach screenshot',
  unconfirmed:'Attachment unconfirmed. Check the draft before pasting again',
  clipboardChanged:'Clipboard changed. Capture again',
  operationFailed:'Capture failed',
  permissionRequired:'Permission required'
}
type Capture={outcome:keyof typeof captureLabels,timestamp:number}
const lastCapture=atom<Capture|null>(null)
function describeCapture(result:Capture|null){
  if(!result || !Object.hasOwn(captureLabels,result.outcome) ||
    !Number.isSafeInteger(result.timestamp) || result.timestamp<=0 || result.timestamp>Date.now()) return 'No capture recorded'
  const time=new Date(result.timestamp).toLocaleString(undefined,{dateStyle:'medium',timeStyle:'short'})
  return captureLabels[result.outcome]+' · '+time
}

type Info={lastCapture?:Capture|null,targetID?:string,running?:boolean|null,screen?:boolean,ax?:boolean,post?:boolean,error?:string,note?:string}
const state=atom<Info>({})
const pending=atom('')
const prefs=atom<Record<string,unknown>>({})
async function refresh(){set(prefs,await settings.get())}
async function act(action:string){
  if(read(pending))return
  set(pending,action)
  try{
    const before=read(lastCapture)
    const info=await plugin.request(action,undefined,{timeoutMs:120000}) as Info
    // A capture may finish while the native status probe is in flight.
    if(action==='status' && before===read(lastCapture))set(lastCapture,info.lastCapture??null)
    set(state,action==='stop' && info.error ? {...read(state),...info} : info)
    return info
  }catch(e){
    const previous=action==='stop' ? read(state) : {}
    set(state,{...previous,error:String(e)})
  }
  finally{set(pending,'')}
}
async function boot(){
  await refresh()
  await act('status')
}
export function setup(ctx:PanelContext){
  ctx.subscriptions.push(settings.onDidChange(()=>void refresh()))
  ctx.subscriptions.push(plugin.on('capture.changed',payload=>set(lastCapture,payload as Capture|null)))
  ctx.subscriptions.push(plugin.on('shortcut.changed',payload=>set(state,{...read(state),note:undefined,error:undefined,...(payload as Info)})))
  void boot()
}
export default function Panel(){
  const info=read(state),busy=!!read(pending),opt=read(prefs)
  const shortcut=info.running==null?'Unknown':info.running?'On':'Off'
  const ready=info.ax && info.post
  const notifications=opt.notifications==='errors'||opt.notifications==='off'?opt.notifications:'all'
  const keys=opt.shortcut==='alternate'?'⌃ ⌥ ⌘':'Left ⌘ and Right ⌘'
  return <Stack gap="md">
    <Row justify="between"><Heading>AppShot for Orca</Heading><Badge tone="accent">{busy?'Working…':shortcut}</Badge></Row>
    <Text>Bring a window to the front. Press {keys} together, then release.</Text>
    {shortcut!=='On'?<Button disabled={busy} onPress={()=>act('start')}>Enable shortcut</Button>:null}
    {shortcut!=='Off'?<Button disabled={busy} onPress={()=>act('stop')}>Disable shortcut</Button>:null}
    <Button variant="ghost" disabled={busy} onPress={()=>act('pick')}>Choose window · ⌘⌥⇧P</Button>
    <Separator/>
    <Stack gap="xs">
      <Heading>Last capture</Heading>
      <Text>{describeCapture(read(lastCapture))}</Text>
    </Stack>
    <Separator/>
    <Select label="Chat destination" value={String(opt.target??'current')} options={[
      {value:'current',label:'Selected chat'},{value:'auto',label:'Automatic · 60 sec'},
      {value:'new',label:'New agent tab'},{value:'copy',label:'Clipboard only'}
    ]} onChange={v=>settings.set('target',v)}/>
    {opt.target==='current'?<Text muted size="xs">Uses the selected Orca chat, even when tabs share a name.{info.targetID?' Last checked · '+info.targetID:''}</Text>:null}
    {opt.target==='new'||opt.target==='auto'?<Text muted size="xs">New tabs use Orca’s ⌘⌥T shortcut. AppShot checks the destination before pasting.</Text>:null}
    <Select label="Global shortcut" value={String(opt.shortcut??'both')} options={[{value:'both',label:'Left ⌘ + Right ⌘'},{value:'alternate',label:'⌃ ⌥ ⌘'}]} onChange={v=>settings.set('shortcut',v)}/>
    <Select label="Notifications" value={notifications} options={[
      {value:'all',label:'All'},{value:'errors',label:'Errors only'},{value:'off',label:'Off'}
    ]} onChange={v=>settings.set('notifications',v)}/>
    <Switch label="Preview window text" checked={opt.text===true} onChange={v=>settings.set('text',v)}/>
    <Text muted size="xs">Shortcut captures may include offscreen text. Review it before adding it below the screenshot.</Text>
    <Separator/>
    <Heading>Mac permissions</Heading>
    {info.screen!==undefined?<Stack gap="xs">
      <Text>Screen recording · {info.screen?'On':'Permission required'}</Text>
      <Text>Accessibility · {ready?'On':'Permission required'}</Text>
      {!ready?<Text muted>Allow Accessibility to paste automatically, or press ⌘V in Orca.</Text>:null}
      {!ready||!info.screen?<Button disabled={busy} onPress={()=>act('permissions')}>Request permissions</Button>:null}
    </Stack>:null}
    <Row><Button variant="ghost" disabled={busy} onPress={()=>act('status')}>Refresh</Button>
    <Button disabled={busy||!info.screen} onPress={()=>act('test')}>Test capture</Button></Row>
    {info.error||info.note?<Text>{info.error||info.note}</Text>:null}
    <Text muted size="xs">Captures replace your clipboard. AppShot never sends messages. You can disable the shortcut in the Mac menu bar.</Text>
  </Stack>
}
