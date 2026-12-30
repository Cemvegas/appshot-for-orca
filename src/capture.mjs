export const captureLabels={
  attached:'Screenshot attached',
  copied:'Screenshot copied',
  deliveryFailed:'Couldn’t attach screenshot',
  unconfirmed:'Attachment unconfirmed. Check the draft before pasting again',
  clipboardChanged:'Clipboard changed. Capture again',
  operationFailed:'Capture failed',
  permissionRequired:'Permission required'
}

export function validCapture(value){
  return value !== null && typeof value==='object' && Object.keys(value).length===2 &&
    typeof value.outcome==='string' && Object.hasOwn(captureLabels,value.outcome) &&
    Number.isSafeInteger(value.timestamp) && value.timestamp>0 && value.timestamp<=Date.now()
}
