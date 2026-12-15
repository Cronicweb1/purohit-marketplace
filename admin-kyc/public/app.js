const $ = id => document.getElementById(id);
const show = (id, yes) => { $(id).hidden = !yes; };
const notice = text => { $('notice').textContent = text; };
let config, auth, session, peer, stream, channelTimer, cursor = 0, request, pendingIce = [], facing = 'user', role, generation = 0, polling = false, refreshing;
async function loadConfig() {
  const response = await fetch('./config.json', {cache:'no-store'});
  if (!response.ok) throw Error('Configure the workspace before signing in.');
  config = await response.json();
  if (!config.url || !config.anonKey) throw Error('Supabase configuration is missing.');
  config.url = config.url.replace(/\/$/, '');
}
async function api(path, {method='GET', body, headers={}, token} = {}) {
  if (auth && !token && !path.startsWith('/auth/') && auth.expires_at * 1000 < Date.now()+60000) {
    if (!refreshing) refreshing = api('/auth/v1/token?grant_type=refresh_token',{
      method:'POST',body:{refresh_token:auth.refresh_token}
    }).then(value=>{auth=value;}).finally(()=>{refreshing=null;});
    await refreshing;
  }
  const response = await fetch(config.url + path, {
    method, headers:{apikey:config.anonKey, Authorization:'Bearer '+(token || auth?.access_token || config.anonKey),
      ...(body && !(body instanceof Blob) ? {'Content-Type':'application/json'} : {}), ...headers},
    body:body === undefined ? undefined : body instanceof Blob ? body : JSON.stringify(body)
  });
  const raw = await response.text();
  let data; try { data = raw ? JSON.parse(raw) : null; } catch { data = raw; }
  if (!response.ok) throw Error(data?.message || data?.msg || data?.error_description || 'Request failed ('+response.status+')');
  return data;
}
const rpc = (name, body) => api('/rest/v1/rpc/'+name,{method:'POST',body});
const insert = (table, body) => api('/rest/v1/'+table,{method:'POST',body});
const reviewer = () => ['admin','kyc_reviewer'].includes(auth?.user?.app_metadata?.role);
function el(tag, text) { const n=document.createElement(tag); n.textContent=text; return n; }
function action(parent, text, fn) {
  const b=el('button',text); b.type='button'; b.onclick=()=>run(fn,b); parent.append(b);
}
async function run(fn, button) {
  if (button) button.disabled=true;
  try { await fn(); } catch(e) { notice(e.message || String(e)); }
  finally { if(button) button.disabled=false; }
}
$('loginForm').onsubmit = e => {
  e.preventDefault(); run(async()=>{
    await loadConfig();
    auth=await api('/auth/v1/token?grant_type=password',{method:'POST',body:{email:$('email').value,password:$('password').value}});
    await signedIn();
  });
};
async function signedIn() {
  $('password').value=''; $('code').value='';show('codeForm',false);
  show('login',false);show('workspace',true);show('reviewer',reviewer());await refresh();
}
$('sendCode').onclick=()=>run(async()=>{
  await loadConfig();
  await api('/auth/v1/otp',{method:'POST',body:{email:$('email').value,create_user:false}});
  show('codeForm',true);notice('Enter the code sent to your email.');
});
$('codeForm').onsubmit=e=>{
  e.preventDefault();run(async()=>{
    auth=await api('/auth/v1/verify',{method:'POST',body:{email:$('email').value,token:$('code').value,type:'email'}});
    await signedIn();
  });
};
async function refresh() {
  const rows=await api('/rest/v1/kyc_interviews?select=*&order=created_at.desc');
  $('sessions').replaceChildren();
  for (const s of rows) {
    const row=el('div',s.id+' · '+s.status); row.className='row';
    if (['open','active'].includes(s.status) && (s.reviewer_id===auth.user.id || s.pandit_id===auth.user.id)) action(row,'Open room',()=>openRoom(s));
    else action(row,'View evidence',()=>{session=s;role=reviewer() && s.reviewer_id===auth.user.id?'reviewer':'applicant';show('room',true);show('callControls',false);show('requestControls',false);show('captureControls',false);show('consent',false);return listCaptures();});
    $('sessions').append(row);
  }
  if (!rows.length) $('sessions').append(el('p','No interviews yet.'));
  if (reviewer()) {
    const applicants=await rpc('list_kyc_applicants',{});
    $('applicants').replaceChildren();
    for (const a of applicants) {
      const row=el('div',a.full_name+' · '+a.pandit_id); row.className='row';
      action(row,'Invite to interview',async()=>{await rpc('open_kyc_interview',{p_pandit:a.pandit_id}); await refresh();});
      $('applicants').append(row);
    }
  }
}
$('refresh').onclick=()=>run(refresh);
async function closeMedia() {
  generation++; clearInterval(channelTimer); channelTimer=null;
  if (peer) {peer.onicecandidate=null;peer.close();peer=null;}
  if (stream) {stream.getTracks().forEach(t=>t.stop());stream=null;}
  $('local').srcObject=null; $('remote').srcObject=null;
  show('callControls',false); show('captureControls',false);
}
$('signout').onclick=()=>run(async()=>{
  await closeMedia();
  try { await api('/auth/v1/logout',{method:'POST'}); } finally {
    auth=null;session=null;show('room',false);show('workspace',false);show('login',true);
  }
});
const idNames={aadhaar:'Aadhaar',voter_id:'Voter ID',pan:'PAN',
  driving_licence:'Driving licence',passport:'Passport',ration_card:'Ration card'};
function configureIdRule(s) {
  const both=['aadhaar','voter_id'].includes(s.id_type);
  const optionalBack=['driving_licence','ration_card'].includes(s.id_type);
  $('idRule').textContent=(idNames[s.id_type] || s.id_type)+' · '+
    (both?'Front and back required':optionalBack?'Front required, back optional':
      s.id_type==='passport'?'Photo page required':'Front only');
  const back=$('category').querySelector('[value="id_back"]');
  back.disabled=!both && !optionalBack;
  $('category').querySelector('[value="id_front"]').textContent=
    s.id_type==='passport'?'Passport photo page':'ID front';
  $('category').value='id_front';
}
async function openRoom(s) {
  await closeMedia(); session=s; role=s.reviewer_id===auth.user.id?'reviewer':'applicant';
  cursor=0;pendingIce=[];request=null;configureIdRule(s);show('room',true);show('consent',role==='applicant' && s.status==='open');
  show('requestControls',role==='reviewer');show('captureControls',false);show('preview',false);show('upload',false);show('discard',false);
  await listCaptures();
  if (s.status==='active') await startCall();
  else {
    notice(role==='reviewer'?'Waiting for applicant consent.':'Review the consent notice before joining.');
    if(role==='reviewer') channelTimer=setInterval(()=>run(async()=>{
      const rows=await api('/rest/v1/kyc_interviews?select=*&id=eq.'+s.id);
      if(rows[0]?.status==='active'){clearInterval(channelTimer);channelTimer=null;session=rows[0];await startCall();}
      else if(rows[0]?.status==='cancelled'){await closeMedia();show('room',false);await refresh();}
    }),1500);
  }
}
$('accept').onclick=()=>run(async()=>{
  await rpc('respond_kyc_interview',{p_session:session.id,p_consent:true});session.status='active';show('consent',false);await startCall();
});
$('decline').onclick=()=>run(async()=>{
  await rpc('respond_kyc_interview',{p_session:session.id,p_consent:false});await closeMedia();show('room',false);await refresh();notice('Invitation declined.');
});
async function signal(kind,payload={}) {
  await insert('kyc_interview_signals',{interview_id:session.id,kind,payload});
}
async function startCall() {
  if (!navigator.mediaDevices?.getUserMedia) throw Error('Camera requires HTTPS and a supported browser.');
  stream=await navigator.mediaDevices.getUserMedia({video:{facingMode:facing},audio:true});
  $('local').srcObject=stream;
  peer=new RTCPeerConnection({iceServers:config.iceServers || [{urls:'stun:stun.l.google.com:19302'}]});
  stream.getTracks().forEach(t=>peer.addTrack(t,stream));
  peer.ontrack=e=>{ $('remote').srcObject=e.streams[0]; };
  peer.onicecandidate=e=>{if(e.candidate) run(()=>signal('ice',e.candidate.toJSON()));};
  peer.onconnectionstatechange=()=>{if(peer) notice('Call connection: '+peer.connectionState);};
  show('callControls',true);
  await signal('ready');
  clearInterval(channelTimer);channelTimer=setInterval(()=>run(poll),1500);await poll();
}
async function drainIce() {
  for (const c of pendingIce) await peer.addIceCandidate(c);
  pendingIce=[];
}
async function poll() {
  if (polling || !peer || !session) return;
  polling=true;const gen=generation;
  try {
    const events=await api('/rest/v1/kyc_interview_signals?select=id,sender_id,kind,payload&interview_id=eq.'+session.id+'&id=gt.'+cursor+'&order=id.asc');
    for (const e of events) {
      if(gen!==generation || !peer) break;
      cursor=e.id;if(e.sender_id===auth.user.id) continue;
      if(e.kind==='ready' && role==='reviewer') {
        if(peer.signalingState==='stable') { const offer=await peer.createOffer();await peer.setLocalDescription(offer);await signal('offer',peer.localDescription.toJSON()); }
      } else if(e.kind==='offer' && role==='applicant') {
        await peer.setRemoteDescription(e.payload);await drainIce();const answer=await peer.createAnswer();await peer.setLocalDescription(answer);await signal('answer',peer.localDescription.toJSON());
      } else if(e.kind==='answer' && role==='reviewer') {
        await peer.setRemoteDescription(e.payload);await drainIce();
      } else if(e.kind==='ice') {
        if(peer.remoteDescription) await peer.addIceCandidate(e.payload);else pendingIce.push(e.payload);
      } else if(e.kind==='capture_request' && role==='applicant') {
        request=e.payload; $('captureTitle').textContent='Requested: '+request.label;show('captureControls',true);show('preview',false);show('upload',false);show('discard',false);
      } else if(e.kind==='hangup') { await closeMedia();notice('The other participant left the call.'); }
    }
  } finally {polling=false;}
}
$('request').onclick=()=>run(async()=>{
  const category=$('category').value;
  const label=$('label').value.trim() || ({id_front:'ID front',id_back:'ID back',transcript:'Academic transcript'}[category] || '');
  if(!label) throw Error('Enter a label for the custom transcript.');
  if(!peer) throw Error('Start the call first.');
  await signal('capture_request',{category,label});notice('Capture request sent.');
});
$('switchCamera').onclick=()=>run(async()=>{
  if(!stream || !peer) throw Error('Call is not active.');
  const next=facing==='user'?'environment':'user';
  const video=await navigator.mediaDevices.getUserMedia({video:{facingMode:{ideal:next}},audio:false});
  const track=video.getVideoTracks()[0], old=stream.getVideoTracks()[0];
  const sender=peer.getSenders().find(s=>s.track?.kind==='video');
  if(!sender){track.stop();throw Error('Video sender unavailable.');}
  await sender.replaceTrack(track);stream.removeTrack(old);old.stop();stream.addTrack(track);$('local').srcObject=stream;facing=next;
});
$('snapshot').onclick=()=>run(async()=>{
  if(!request || !$('local').videoWidth) throw Error('Wait for the camera and a capture request.');
  const c=$('preview'),v=$('local');c.width=v.videoWidth;c.height=v.videoHeight;c.getContext('2d').drawImage(v,0,0);show('preview',true);show('upload',true);show('discard',true);
});
$('discard').onclick=()=>{show('preview',false);show('upload',false);show('discard',false);};
$('upload').onclick=()=>run(async()=>{
  if(!request || !session) throw Error('No capture request.');
  const blob=await new Promise(resolve=>$('preview').toBlob(resolve,'image/jpeg',0.85));
  if(!blob || blob.size>5242880) throw Error('Image could not be prepared or exceeds 5 MB.');
  const path=auth.user.id+'/'+session.id+'/'+crypto.randomUUID()+'.jpg';
  await api('/storage/v1/object/kyc-interview-evidence/'+path,{method:'POST',body:blob,headers:{'Content-Type':'image/jpeg'}});
  await insert('kyc_interview_captures',{interview_id:session.id,category:request.category,label:request.label,storage_path:path});
  request=null;show('captureControls',false);notice('Private image uploaded.');await listCaptures();
});
async function listCaptures() {
  const rows=await api('/rest/v1/kyc_interview_captures?select=*&interview_id=eq.'+session.id+'&order=created_at.asc');
  $('captures').replaceChildren();
  for(const c of rows) {
    const row=el('div',c.label+' · '+c.category);row.className='row';
    action(row,'View privately',async()=>{
      const data=await api('/storage/v1/object/sign/kyc-interview-evidence/'+c.storage_path,{method:'POST',body:{expiresIn:300}});
      const url=config.url+'/storage/v1'+data.signedURL;
      const img=document.createElement('img');img.alt=c.label;img.src=url;img.style.maxWidth='100%';row.append(img);
    });$('captures').append(row);
  }
}
$('hangup').onclick=()=>run(async()=>{if(peer) await signal('hangup');
  if(role==='applicant') {await rpc('withdraw_kyc_interview',{p_session:session.id});show('room',false);await refresh();}
  await closeMedia();notice('Call left.');});
$('complete').onclick=()=>run(async()=>{await rpc('finish_kyc_interview',{p_session:session.id,p_complete:true});await closeMedia();show('room',false);await refresh();notice('Interview marked complete.');});
$('cancel').onclick=()=>run(async()=>{await rpc('finish_kyc_interview',{p_session:session.id,p_complete:false});await closeMedia();show('room',false);await refresh();notice('Interview cancelled.');});
window.addEventListener('pagehide',()=>{if(stream) stream.getTracks().forEach(t=>t.stop());if(peer)peer.close();});
