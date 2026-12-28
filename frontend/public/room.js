"use strict";
const el=id=>document.getElementById(id);
// Preserve the active call and track state when switching languages.
const roomArabic = {
  "Video visit · Veterinary Workspace": "زيارة بالفيديو · مساحة العمل البيطرية",
  "Veterinary Workspace": "مساحة العمل البيطرية",
  "Video consultation": "استشارة بالفيديو",
  "For testing on a trusted network. Verify the other participant privately first. Starting shares your camera, microphone and network address with the other participant. No recording is provided.": "للاختبار على شبكة موثوقة. تحقّق أولًا من هوية الطرف الآخر بشكل خاص. عند البدء تُشارك الكاميرا والميكروفون وعنوان الشبكة مع الطرف الآخر. لا تتوفر خدمة تسجيل.",
  "Private invitation code": "رمز الدعوة الخاص",
  "Join video visit": "انضم إلى الزيارة",
  "Camera and microphone are off.": "الكاميرا والميكروفون مغلقان.",
  "Participant": "المشارك",
  "My video": "الفيديو الخاص بي",
  "Mute": "كتم الصوت",
  "Unmute": "إلغاء كتم الصوت",
  "Stop camera": "إيقاف الكاميرا",
  "Start camera": "تشغيل الكاميرا",
  "Leave visit": "مغادرة الزيارة",
  "Return to workspace": "العودة إلى مساحة العمل",
  "Start and create invitation": "بدء الزيارة وإنشاء دعوة",
  "Visit ended. Camera and microphone are off.": "انتهت الزيارة. الكاميرا والميكروفون مغلقان.",
  "Checking access…": "جارٍ التحقق من صلاحية الوصول…",
  "Confirm access to your camera and microphone.": "اسمح بالوصول إلى الكاميرا والميكروفون.",
  "Connected": "متصل",
  "Connection ended. Start a new call to reconnect.": "انتهى الاتصال. ابدأ مكالمة جديدة لإعادة الاتصال.",
  "Establishing a private connection…": "جارٍ إنشاء اتصال خاص…",
  "Share this code privately with the verified owner. It expires in five minutes.": "شارك الرمز بشكل خاص مع المالك بعد التحقق منه. تنتهي صلاحيته بعد خمس دقائق.",
  "Connecting…": "جارٍ الاتصال…",
  "Could not join. Check the code, camera access and network. The vet can create a fresh invitation.": "تعذر الانضمام. تحقق من الرمز وإذن الكاميرا والشبكة. يمكن للطبيب إنشاء دعوة جديدة."
};
const labels = new Map();
let rtl = false;
try { rtl = localStorage.getItem("vet.language") === "ar"; } catch {}
function entry(node, key) {
  labels.set(node, key);
  const value = rtl ? roomArabic[key] ?? key : key;
  if(node.tagName === "VIDEO") node.setAttribute("aria-label", value);
  else node.textContent = value;
}
function renderLanguage() {
  document.documentElement.dir = rtl ? "rtl" : "ltr";
  document.documentElement.lang = rtl ? "ar" : "en";
  el("language").lang = rtl ? "en" : "ar";
  el("language").textContent = rtl ? "English" : "العربية";
  labels.forEach((key, node) => entry(node, key));
}
document.querySelectorAll("title,header span,h1,section>p:first-of-type,#ticket span,button:not(#language),#status,video,a")
  .forEach(node => labels.set(node, node.getAttribute("aria-label") || node.textContent));
renderLanguage();
el("language").onclick = () => {
  rtl = !rtl;
  renderLanguage();
  try { localStorage.setItem("vet.language", rtl ? "ar" : "en"); } catch {}
};
const record=location.hash.slice(1);
const host=/^[a-f0-9-]{36}$/.test(record);
const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms));
let session;
if(host){
  el("ticket").hidden=true;
  el("code").readOnly=true;
  el("code").onclick=()=>el("code").select();
  entry(el("start"), "Start and create invitation");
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
  entry(el("status"), message);
}
el("end").onclick=()=>leave();
window.addEventListener("pagehide",()=>leave());
for(const [id,kind,on,off] of [["mic","audio","Mute","Unmute"],["camera","video","Stop camera","Start camera"]]){
  el(id).onclick=()=>{
    const track=session?.stream?.getTracks().find(x=>x.kind===kind);
    if(track){track.enabled=!track.enabled;entry(el(id), track.enabled?on:off);}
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
  entry(el("status"), "Checking access…");
  const code=el("code").value.trim();
  try{
    let offer,ice;
    if(host){
      const r=await fetch("/api/auth/me",{cache:"no-store",signal:AbortSignal.timeout(10000)});
      if(!r.ok)throw Error();
      const user=await r.json();
      if(user.user.role!=="vet" || !user.csrfToken)throw Error();
      call.csrf=user.csrfToken;
      ice=await api(call,"ice",{id:record});
    }else{
      offer=await api(call,"offer",{code});
      ice=offer.ice;
    }
    if(session!==call)return;
    entry(el("status"), "Confirm access to your camera and microphone.");
    const stream=await navigator.mediaDevices.getUserMedia({audio:true,video:true});
    if(session!==call){stream.getTracks().forEach(t=>t.stop());return;}
    call.stream=stream;
    el("self").srcObject=stream;
    el("screen").hidden=el("controls").hidden=false;
    entry(el("mic"), "Mute");
    entry(el("camera"), "Stop camera");
    const pc=call.pc=new RTCPeerConnection(ice);
    stream.getTracks().forEach(track=>pc.addTrack(track,stream));
    pc.ontrack=event=>{if(session===call)el("remote").srcObject=event.streams[0];};
    pc.onconnectionstatechange=()=>{
      if(session!==call)return;
      if(pc.connectionState==="connected")entry(el("status"), "Connected");
      if(["closed","failed","disconnected"].includes(pc.connectionState))leave("Connection ended. Start a new call to reconnect.");
    };
    entry(el("status"), "Establishing a private connection…");
    if(host){
      const sdp=await signal(call,await pc.createOffer());
      const created=await api(call,"create",{id:record,sdp});
      if(session!==call){await api(call,"close",{id:created.id});return;}
      call.room=created.id;
      el("ticket").hidden=false;
      el("code").value=created.code;
      entry(el("status"), "Share this code privately with the verified owner. It expires in five minutes.");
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
    if(pc.connectionState!=="connected")entry(el("status"), "Connecting…");
    await delay(35000);
    if(session===call && pc.connectionState!=="connected")throw Error();
  }catch{
    if(session===call)leave("Could not join. Check the code, camera access and network. The vet can create a fresh invitation.");
  }
};
