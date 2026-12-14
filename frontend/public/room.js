"use strict";
const el=id=>document.getElementById(id);
const record=location.hash.slice(1);
const host=/^[a-f0-9-]{36}$/.test(record);
const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms));
let session;
if(host){
  el("ticket").hidden=true;
  el("code").readOnly=true;
  el("code").onclick=()=>el("code").select();
  el("start").textContent="Start and create invitation";
}else el("code").type="password";

async function api(call, action, data){
  const response=await fetch(host?"/api/rooms":"/api/owner-call",{
    method:"POST",credentials:"same-origin",cache:"no-store",signal:AbortSignal.timeout(10000),
    keepalive:action==="close",
    headers:{"Content-Type":"application/json",...(host?{"X-CSRF-Token":call.csrf,"Idempotency-Key":crypto.randomUUID()}:{})},
    body:JSON.stringify({action,...data})
  });
  if(!response.ok) throw Error("Call unavailable");
  return response.json();
}
function leave(message="Visit ended. Camera and microphone are off."){
  const call=session;
  session=null;
  if(call?.room) void api(call,"close",{id:call.room}).catch(()=>{});
  call?.pc?.close();
  call?.stream?.getTracks().forEach(track=>track.stop());
  el("self").srcObject=el("remote").srcObject=null;
  el("screen").hidden=el("controls").hidden=true;
  el("start").disabled=false;
  el("ticket").hidden=host;
  el("code").value="";
  el("status").textContent=message;
}
el("end").onclick=()=>leave();
window.addEventListener("pagehide",()=>leave());
for(const [id,kind,on,off] of [["mic","audio","Mute","Unmute"],["camera","video","Stop camera","Start camera"]]){
  el(id).onclick=()=>{
    const track=session?.stream?.getTracks().find(x=>x.kind===kind);
    if(track){track.enabled=!track.enabled;el(id).textContent=track.enabled?on:off;}
  };
}
async function signal(call, local){
  const pc=call.pc;
  await pc.setLocalDescription(local);
  for(let i=0;pc.iceGatheringState!=="complete" && session===call && i<100;i++)await delay(100);
  if(session!==call || pc.iceGatheringState!=="complete")throw Error("Connection unavailable");
  return pc.localDescription.sdp;
}
el("start").onclick=async()=>{
  if(session)return;
  const call=session={};
  el("start").disabled=true;
  el("status").textContent="Checking access…";
  const code=el("code").value.trim();
  try{
    let offer;
    if(host){
      const r=await fetch("/api/auth/me",{cache:"no-store",signal:AbortSignal.timeout(10000)});
      if(!r.ok)throw Error();
      const user=await r.json();
      if(user.user.role!=="vet" || !user.csrfToken)throw Error();
      call.csrf=user.csrfToken;
    }else offer=await api(call,"offer",{code});
    if(session!==call)return;
    el("status").textContent="Confirm access to your camera and microphone.";
    const stream=await navigator.mediaDevices.getUserMedia({audio:true,video:true});
    if(session!==call){stream.getTracks().forEach(t=>t.stop());return;}
    call.stream=stream;
    el("self").srcObject=stream;
    el("screen").hidden=el("controls").hidden=false;
    el("mic").textContent="Mute";
    el("camera").textContent="Stop camera";
    const pc=call.pc=new RTCPeerConnection({iceServers:[]});
    stream.getTracks().forEach(track=>pc.addTrack(track,stream));
    pc.ontrack=event=>{if(session===call)el("remote").srcObject=event.streams[0];};
    pc.onconnectionstatechange=()=>{
      if(session!==call)return;
      if(pc.connectionState==="connected")el("status").textContent="Connected";
      if(["closed","failed","disconnected"].includes(pc.connectionState))leave("Connection ended. Start a new call to reconnect.");
    };
    el("status").textContent="Establishing a private connection…";
    if(host){
      const sdp=await signal(call,await pc.createOffer());
      const created=await api(call,"create",{id:record,sdp});
      if(session!==call){await api(call,"close",{id:created.id});return;}
      call.room=created.id;
      el("ticket").hidden=false;
      el("code").value=created.code;
      el("status").textContent="Share this code privately with the verified owner. It expires in five minutes.";
      const until=Date.now()+300000;
      while(session===call){
        await delay(2000);
        if(session!==call)return;
        if(Date.now()>until)throw Error();
        const reply=await api(call,"poll",{id:created.id});
        if(reply.sdp){
          await pc.setRemoteDescription({type:"answer",sdp:reply.sdp});
          await api(call,"close",{id:created.id});
          call.room=null;
          break;
        }
      }
    }else{
      await pc.setRemoteDescription({type:"offer",sdp:offer.sdp});
      const sdp=await signal(call,await pc.createAnswer());
      await api(call,"answer",{code,sdp});
    }
    if(session!==call)return;
    el("code").value="";
    el("ticket").hidden=true;
    if(pc.connectionState!=="connected")el("status").textContent="Connecting…";
    await delay(35000);
    if(session===call && pc.connectionState!=="connected")throw Error();
  }catch{
    if(session===call)leave("Could not join. Check the code, camera access and network. The vet can create a fresh invitation.");
  }
};
