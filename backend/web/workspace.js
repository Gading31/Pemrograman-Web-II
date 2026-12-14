import {renderModule,modules,el,clearPrivateUi,explain} from "./operations.js";
const $=s=>document.querySelector(s),message=s=>$("#notice").textContent=s;
const channel=new BroadcastChannel("npos-backend-logout"),assignKey="npos-backend-assignment",logoutKey="npos-backend-logout-pending",pendingKey="npos-backend-pending-write-v1";
const roleNames={HQ_ADMIN:"Admin Pusat",REGION_MANAGER:"Pengelola Wilayah",BRANCH_MANAGER:"Kepala Cabang",WAREHOUSE_STAFF:"Petugas Gudang",CASHIER:"Kasir"};
const digest=async value=>Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(JSON.stringify(value))))).map(x=>x.toString(16).padStart(2,"0")).join("");
const pendingSlot=(owner,assignment)=>pendingKey+":"+owner+":"+assignment;
function pendingRead(owner,assignment){try{
 const scoped=pendingSlot(owner,assignment),own=sessionStorage.getItem(scoped),legacy=sessionStorage.getItem(pendingKey);
 for(const [raw,slot] of [[legacy,pendingKey],[own,scoped]]){
  if(!raw)continue;const p=JSON.parse(raw);
  if(slot===pendingKey&&p.assignment!==assignment)continue;
  if(!/^[0-9a-f-]{36}$/i.test(p.key)||!p.assignment||!p.operation||!/^[0-9a-f]{64}$/.test(p.hash))throw Error();
  if(slot===scoped&&(p.owner!==owner||p.assignment!==assignment))throw Error();
  return {...p,slot};
 }
 return null;
}catch{throw Object.assign(Error(),{code:"OPERATION_PENDING"});}}
function pendingSave(value,slot){try{if(value){const {slot:ignored,...stored}=value;sessionStorage.setItem(slot,JSON.stringify(stored));}else sessionStorage.removeItem(slot);}catch{throw Object.assign(Error(),{code:"PENDING_STORAGE_UNAVAILABLE"});}}
async function pendingStatus(p){const result=await call("/api/write-status/"+p.key,{selector:p.assignment});return result.data;}
let generation=0,ctx=null,session=false,refreshing=null,lastActivity=0,held=false,loading=false,profileId=null,expiryTimer=null;
function scheduleExpiry(d){clearTimeout(expiryTimer);const ms=Math.min(Date.parse(d.idleExpiresAt),Date.parse(d.absoluteExpiresAt))-Date.parse(d.serverNow);if(Number.isFinite(ms))expiryTimer=setTimeout(()=>{if(session)void restore();},Math.max(1000,ms+250));}
function privateClear(){generation++;ctx=null;$("#content").replaceChildren();$("#nav").replaceChildren();$("#profile").textContent="";$("#assignments").replaceChildren();$("#session").hidden=true;clearPrivateUi();if($("#dialog").open)$("#dialog").close();$("#dialog-content").replaceChildren();}
function signedOut(){clearTimeout(expiryTimer);privateClear();session=false;profileId=null;sessionStorage.removeItem(assignKey);$("#login").hidden=false;$("#retry").hidden=true;$("#leave").hidden=true;$("#credentials").reset();$("#credentials").elements.email.focus();}
function locked(msg){clearTimeout(expiryTimer);privateClear();$("#login").hidden=true;$("#retry").hidden=false;$("#leave").hidden=false;message(msg);}
async function request(path,{method="GET",data,selector,idem}={}){
 const headers={};if(method==="POST"){headers["Content-Type"]="application/json";headers["X-Npos-Request"]="1";}
 if(selector)headers["X-Active-Assignment"]=selector;if(idem)headers["Idempotency-Key"]=idem;
 let r;try{r=await fetch(path,{method,headers,credentials:"same-origin",cache:"no-store",redirect:"error",body:method==="POST"?JSON.stringify(data??{}):undefined});}
 catch{throw Object.assign(Error(),{code:"NETWORK_UNAVAILABLE"});}
 let result=null;if(r.status!==204){try{result=await r.json();}catch{throw Object.assign(Error(),{status:503,code:"NETWORK_UNAVAILABLE"});}}
 if(!r.ok) throw Object.assign(Error(),{code:result.code,status:r.status});
 return result;
}
async function call(path,args={},renew=true,stale=true){
 try{return await request(path,args);}
 catch(e){
  if(e.code==="SESSION_REFRESH_REQUIRED"&&renew){
   if(!refreshing)refreshing=request("/api/auth/refresh",{method:"POST"}).finally(()=>refreshing=null);
   scheduleExpiry(await refreshing);return call(path,args,false,stale);
  }
  if(e.code==="SESSION_PROOF_STALE"&&stale)return call(path,args,renew,false);
  throw e;
 }
}
function onError(e){
 if(e.code==="STALE_VIEW")return;
 if(["SESSION_REQUIRED","SESSION_EXPIRED","SESSION_INVALID","SESSION_REVOKED","SESSION_REAUTH_REQUIRED"].includes(e.code)){signedOut();message(explain(e.code));}
 else if(e.code==="ASSIGNMENT_NOT_AVAILABLE"){sessionStorage.removeItem(assignKey);privateClear();void restore();}
 else if(e.status===503||["NETWORK_UNAVAILABLE","REFRESH_IN_PROGRESS","SESSION_PROOF_STALE","APP_ACCESS_DENIED"].includes(e.code)){locked(explain(e.code));}
 else message(explain(e.code));
}
const route=()=>location.hash.slice(1)||"workspace";
function allowed(id){return id==="workspace"||modules.some(m=>m.id===id&&m.allowed(ctx?.permissions??[]));}
async function workspace(){
 const selected=$("#assignments").value,turn=++generation,previous=ctx;ctx=null;$("#content").replaceChildren();$("#nav").replaceChildren();if($("#dialog").open)$("#dialog").close();
 try{
 if(!selected||previous?.assignment.assignment_id!==selected)clearPrivateUi();
 if(!selected){sessionStorage.removeItem(assignKey);$("#title").textContent="Pilih penugasan";return;}
 const next=await call("/api/auth/context",{selector:selected});if(turn!==generation)return;
 if(previous&&JSON.stringify(previous.permissions)!==JSON.stringify(next.permissions))clearPrivateUi();
 ctx={...next,profileId};sessionStorage.setItem(assignKey,selected);
 for(const m of [{id:"workspace",label:"Ruang kerja"},...modules.filter(m=>m.allowed(ctx.permissions))]){
  const a=el("a",m.label);a.href="#"+m.id;if(m.id===route())a.setAttribute("aria-current","page");$("#nav").append(a);
 }
 if(!allowed(route())){$("#module").setAttribute("aria-busy","false");$("#title").textContent="Akses ditolak";message("Penugasan ini tidak memiliki akses ke halaman tersebut.");return;}
 $("#module").setAttribute("aria-busy","true");
 const api=async(op,input={},method="GET",key)=>{
  if(turn!==generation)throw Object.assign(Error(),{code:"STALE_VIEW"});
  const path=method==="GET"?"/api/read/"+op+"?"+new URLSearchParams(input):"/api/write/"+op;
  let out;
  if(method==="POST"){
   const hash=await digest(input);let pending=pendingRead(profileId,selected);
   if(pending&&(pending.operation!==op||pending.hash!==hash))throw Object.assign(Error(),{code:"OPERATION_PENDING"});
   if(!pending){pending={key:key??crypto.randomUUID(),owner:profileId,assignment:selected,operation:op,hash,slot:pendingSlot(profileId,selected)};pendingSave(pending,pending.slot);}
   try{out=await call(path,{method,selector:selected,data:input,idem:pending.key});pendingSave(null,pending.slot);}
   catch(error){
    try{const status=await pendingStatus(pending);
     if(status.status==="COMPLETED"&&status.operation===op){pendingSave(null,pending.slot);out={data:status.result};}
     else if(status.status==="NOT_FOUND"&&[400,409,422].includes(error.status))pendingSave(null,pending.slot);
    }catch{/* Preserve the key when status cannot be established. */}
    if(!out)throw error;
   }
  }else out=await call(path,{method,selector:selected,data:input});
  if(turn!==generation)throw Object.assign(Error(),{code:"STALE_VIEW"});return out.data;
 };
 const scope=(await call("/api/foundation/scope",{selector:selected})).data;if(turn!==generation)return;
 $("#title").textContent=modules.find(m=>m.id===route())?.label??"Ruang kerja";
 const panel=el("div");$("#content").replaceChildren(panel);
 if(route()==="workspace"){panel.append(el("p","Penugasan "+ctx.assignment.role_key),el("h2","Cakupan organisasi"));
 for(const group of Object.values(scope))for(const row of group)panel.append(el("p",row.display_name));}
 else await renderModule(route(),{panel,api,scope,context:ctx,report:onError,message,valid:()=>turn===generation});
 if(turn===generation)$("#module").setAttribute("aria-busy","false");
 }catch(error){if(turn===generation)onError(error);}
}
async function restore(){
 if(localStorage.getItem(logoutKey)){locked("Permintaan keluar perlu diselesaikan.");return;}
 const turn=++generation;$("#retry").hidden=true;$("#content").replaceChildren();$("#nav").replaceChildren();
 try{
  const sessionState=await call("/api/auth/session");const d=await call("/api/auth/assignments");if(turn!==generation)return;scheduleExpiry(sessionState);
  session=true;profileId=d.profile.user_id;$("#leave").hidden=true;$("#login").hidden=true;$("#session").hidden=false;$("#profile").textContent=d.profile.display_name;
  const select=$("#assignments");select.replaceChildren(new Option("Pilih penugasan",""));
  for(const a of d.assignments){
   const entities=(await call("/api/foundation/scope",{selector:a.assignment_id})).data;
   const scopeId=a.warehouse_id??a.branch_id??a.region_id??a.organization_id;
   const scopeName=Object.values(entities).flat().find(row=>Object.values(row).includes(scopeId))?.display_name??"Cakupan tidak tersedia";
   select.append(new Option((roleNames[a.role_key]??a.role_key)+" · "+scopeName,a.assignment_id));
  }
  const saved=sessionStorage.getItem(assignKey);
  select.value=d.assignments.some(a=>a.assignment_id===saved)?saved:d.assignments.length===1?d.assignments[0].assignment_id:"";
  let pendingNotice="";const pending=select.value?pendingRead(profileId,select.value):null;if(pending){
   try{const state=await pendingStatus(pending);if(state.status==="COMPLETED"&&state.operation===pending.operation){pendingSave(null,pending.slot);pendingNotice="Operasi sebelumnya sudah tersimpan.";}else pendingNotice="Hasil operasi sebelumnya belum tercatat. Ulangi isian yang sama untuk memakai ID operasi semula.";}catch{pendingNotice="Hasil operasi sebelumnya belum pasti. ID operasi dipertahankan.";}
  }
  message(pendingNotice||(d.assignments.length?"":"Belum ada penugasan aktif. Hubungi Admin Pusat."));await workspace();
 }catch(e){if(turn===generation)onError(e);}
}
async function logout(){
 if(held)return;held=true;localStorage.setItem(logoutKey,"1");channel.postMessage("pending");locked("Menyelesaikan permintaan keluar…");
 try{const r=await request("/api/auth/logout",{method:"POST"});localStorage.removeItem(logoutKey);channel.postMessage("closed");signedOut();
  message(r?.status==="AUTH_REVOCATION_UNCONFIRMED"?"Sesi ruang kerja ditutup. Pencabutan sesi Auth belum terkonfirmasi.":"Anda telah keluar.");}
 catch{locked("Keluar belum terkonfirmasi. Coba lagi.");}finally{held=false;}
}
channel.onmessage=e=>{if(e.data==="pending")locked("Keluar sedang diproses.");if(e.data==="closed"){signedOut();message("Anda telah keluar.");}};
window.addEventListener("storage",e=>{if(e.key===logoutKey&&e.newValue)locked("Keluar sedang diproses.");});
$("#credentials").onsubmit=async e=>{e.preventDefault();if(loading)return;loading=true;const form=e.currentTarget;form.querySelector("button").disabled=true;
 try{await request("/api/auth/login",{method:"POST",data:{email:form.elements.email.value,password:form.elements.password.value}});form.reset();await restore();}
 catch(err){onError(err);}finally{form.elements.password.value="";form.querySelector("button").disabled=false;loading=false;}};
$("#logout").onclick=logout;$("#leave").onclick=logout;$("#retry").onclick=()=>localStorage.getItem(logoutKey)?logout():restore();
$("#assignments").onchange=()=>workspace().catch(onError);window.onhashchange=()=>{if(session)workspace().catch(onError);};
document.addEventListener("visibilitychange",()=>{if(!document.hidden&&session)void restore();});
document.addEventListener("pointerdown",activity);document.addEventListener("keydown",activity);
function activity(e){if(e.isTrusted&&ctx&&!held&&Date.now()-lastActivity>60000){lastActivity=Date.now();call("/api/auth/activity",{method:"POST",selector:ctx.assignment.assignment_id}).then(scheduleExpiry).catch(onError);}}
const root=document.documentElement;root.dataset.theme=localStorage.getItem("npos-backend-theme")??(matchMedia("(prefers-color-scheme: dark)").matches?"dark":"light");
$("#theme").onclick=()=>{root.dataset.theme=root.dataset.theme==="dark"?"light":"dark";localStorage.setItem("npos-backend-theme",root.dataset.theme);};
void restore();
