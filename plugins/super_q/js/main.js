// Campaign, local progress, controls and camera. All coordinates use tile units.
(function(){
  const SM=window.SM, {W,E,T,audio:A}=SM;
  const $=id=>document.getElementById(id);
  const G=SM.G={state:'boot',level:0,score:0,coins:0,lives:3,time:400,hi:0,camMode:0,
    timer:0,clearCam:null,musicSpd:1,hurried:false,checkpoint:0,unlocked:0,finished:new Set()};
  const IDLE={up:false,left:false,right:false,jump:false,run:false,down:false,jumpPressed:false,firePressed:false};
  const inp=SM.input={...IDLE}, held=new Map();
  const titleOf=i=>SM.levelNames[i].slice(6)+'　'+SM.routes[i][0];
  let L,camX=8,camY=6.3,save,entry,returnState='title',last=0;
  const storage='sm3d_v2';
  const valid=i=>Number.isInteger(i)&&i>=0&&i<SM.levels.length;
  G.shards=Array(32).fill(0);
  const marks=Array.from({length:8},(_,mask)=>[1,2,4].map(bit=>mask&bit?'✦':'✧').join(''));
  const badges=marks.map(row=>row.replaceAll('✧','<span class="empty">✧</span>'));
  const total=()=>G.shards.reduce((n,m)=>n+(m&1)+(m>>1&1)+(m>>2&1),0);
  function restoreShards(list){
    if(Array.isArray(list)&&list.length===32&&list.every(n=>Number.isInteger(n)&&n>=0&&n<=7))
      G.shards=list.slice();
  }
  let host;
  function restore(){
    if(host){
      const {hi,open,done,muted}=host.progress;
      restoreShards(host.progress.shards);
      G.hi=hi; G.unlocked=open; G.finished=new Set(done.filter(valid)); A.setMuted(muted);
      return;
    }
    try {
      G.hi=Number(localStorage.getItem('sm3d_hi'))||0;
      const data=JSON.parse(localStorage.getItem(storage)||'{}');
      restoreShards(data.shards);
      if(valid(data.open)) G.unlocked=data.open;
      if(Array.isArray(data.done)) G.finished=new Set(data.done.filter(valid));
      A.setMuted(!!data.muted);
    } catch {}
  }
  function remember(){
    const data={open:G.unlocked,done:[...G.finished],muted:A.muted,shards:G.shards};
    if(host)host.saveProgress({...data,hi:G.hi});
    else try { localStorage.setItem(storage,JSON.stringify(data)); } catch {}
  }
  G.addScore=n=>{
    G.score+=n;
    if(G.score>G.hi){ G.hi=G.score;if(host)return;try{localStorage.setItem('sm3d_hi',String(G.hi));}catch{} }
  };
  G.takeShard=it=>{
    const bit=1<<it.slot;
    if(G.shards[G.level]&bit)return;
    G.shards[G.level]|=bit;
    const full=G.shards[G.level]===7,points=full?3600:1200;
    G.addScore(points);remember();
    if(full)W.ribbons(it.x,it.y);
    A.sfx.shard(full); W.spark(it.x,it.y,0xffdc73,16,5);
    W.popup(it.x,it.y+1,'+'+points,'#ffe06a');
    notice(total()===96?'星芒收集完成　96 / 96':full?'本关星芒已集齐！':'星芒　'+marks[G.shards[G.level]],1.5);
  };
  G.addCoin=()=>{if(++G.coins===100){G.coins=0;G.addLife();A.sfx.oneup();}};
  G.addLife=()=>G.lives++;
  G.themeMusic=()=>E.inRoom()?'vault':E.boss?.hp?'guard':
    ({snow:'sky',storm:'sky',dusk:'sky',shore:'over'})[L.theme]||L.theme;
  G.musicSpeed=()=>G.musicSpd;
  G.playMusic=()=>A.music(E.p.star>0?'star':G.themeMusic(),G.musicSpd);
  const snapshot=x=>({x,score:G.score,coins:G.coins,lives:G.lives,power:E.p.power});
  G.savePoint=x=>{
    if(x<=G.checkpoint)return;
    save=snapshot(x); G.checkpoint=x;
    notice('复活灯已点亮',1.7);
  };
  function loadLevel(i,resume=false) {
    G.level=i; L=SM.levels[i]();
    W.buildLevel(L); E.loadLevel(L);
    if(!resume) {
      G.checkpoint=0; entry=save=snapshot(L.startX);
    } else {
      G.score=save.score; G.coins=save.coins; G.lives=Math.min(G.lives,save.lives);
      E.resetPlayer(save.x,L.G); E.p.invuln=1.4;
    }
    G.time=400; G.hurried=false; G.musicSpd=1; G.clearCam=null; A.setSpeed(1);
    G.focus(); notice('',0); hud();
  }
  function state(s){
    if(host && ['dying','gameover','paused','title','intro'].includes(s) && G.state!=='boot')remember();
    G.state=s;
    if(s!=='play') clearInput();
    document.body.dataset.state=s;
    wake();
    overlay();hud();
  }
  function intro() { state('intro');G.timer=1.05;A.stopMusic(); }
  G.start=(i=0)=>{
    if(!valid(i)||i>G.unlocked)return;
    A.init(); G.score=G.coins=0; G.lives=3; E.setPower(0);
    loadLevel(i);intro();A.sfx.start();
  };
  G.warpTo=i=>{
    if(!valid(i))return;
    G.unlocked=Math.max(G.unlocked,i);remember();loadLevel(i);intro();
  };
  function home(){
    A.stopMusic(); E.setPower(0);loadLevel(0);state('title');
  }
  function confirm(){
    switch(G.state){
      case 'title':G.start(G.unlocked);break;
      case 'paused':pause();break;
      case 'cleared':if(G.level+1<SM.levels.length) G.warpTo(G.level+1);
        else {state('win');A.stopMusic();A.sfx.clear();} break;
      case 'gameover':G.start(G.level);break;
      case 'win':home();break;
      case 'map':state(returnState);break;
    }
  }
  G.confirm=confirm;
  function pause(){
    if(G.state==='play'){ state('paused');A.stopMusic(); }
    else if(G.state==='paused'){ A.init();state('play');G.playMusic(); }
  }
  function map(){
    if(G.state==='map')return confirm();
    if(G.state==='play')pause();
    if(!['title','paused','gameover','win','cleared'].includes(G.state))return;
    returnState=G.state;state('map');
  }
  function mute(){ A.setMuted(!A.muted);remember();hud(); }
  function restart(){
    if(!['play','paused'].includes(G.state))return;
    G.score=entry.score; G.coins=entry.coins; G.lives=Math.min(entry.lives,G.lives);
    E.setPower(entry.power);loadLevel(G.level);intro();
  }
  G.onDead=()=>{state('dying');G.timer=1.35;};
  G.onClearStart=()=>{state('clear');G.clearCam=L.castleX+2.5;};
  G.onClearDone=()=>{state('tally');G.timer=0.65;};

  // Keep frequently refreshed HUD fields out of the menu DOM.
  function text(id,v){const el=$(id); if(el.textContent!==v) el.textContent=v;}
  let noticeTime=0,shownMask=-1;
  function notice(v,duration){text('notice',v);noticeTime=duration;}
  function hud(){
    text('score',String(G.score).padStart(6,'0'));text('hi',String(G.hi).padStart(6,'0'));
    text('world',L?titleOf(G.level):'');text('coins',String(G.coins).padStart(2,'0'));
    const collected=G.shards[G.level];
    if(shownMask!==collected){
      shownMask=collected;
      $('shards').innerHTML=badges[collected];
    }
    text('lives','× '+G.lives);text('time',String(Math.ceil(G.time)));
    text('bMute',A.muted?'声音关':'声音开');
    $('time').classList.toggle('hurry',G.hurried);
    if(!L) return;
    const b=E.boss;
    const tell={dash:'冲刺',leap:'跳砸',pulse:'脉冲',pair:'双脉冲'};
    text('guard', b?.hp ? SM.guardNames[b.rank]+'   '+'◆'.repeat(b.hp)+'◇'.repeat(b.max-b.hp)
      +(b.phase==='warn'?'　⚠ '+tell[b.attack]:''):'');
    const p=E.p;
    let tip='';
    if(G.state==='play'&&!b?.hp){
      const gate=E.portalAt();
      if(p.transit)tip='';
      else if(p.climb||gate?.vine)tip='↑ 攀爬　↓ 下滑　← → 离开';
      else if(gate?.side)tip='按住 → 进入横管';
      else if(gate)tip=gate.kind==='in'?'↓ 进入密室':gate.kind==='skip'?'↓ 跳关至 '+titleOf(gate.to):'↓ 返回主路';
      else if(p.onGround && L.portals.some(a=>!a.side&&!a.vine&&Math.abs(p.x-a.x)<1.4&&Math.abs(p.y-a.y)<0.03))tip='移到管口中心';
      else if(E.inRoom()) tip=L.cloud?'云顶花园 · 沿浮台收集金币，右侧返回':'密室　·　沿金币向右找到出口';
      else tip=L.intro.find(h=>p.x>=h.x-1.6 && p.x<h.x+5.6)?.text||'';
    }
    if(G.state==='play' && b?.hp){
      const node=E.liveSwitch(b);
      tip=node?'踩核心或跳碰青色晶体　'+(node.x>p.x?'→':'←')+'  '+b.circuit+'/'+b.nodes.length:'跳踩发光核心 · 首轮攻击后晶体亮起';
    }
    text('tip',tip);
    const ratio=E.inRoom()?L.portals[0].x:p.x;
    $('bar').style.transform='scaleX('+Math.min(1,ratio/L.flagX).toFixed(3)+')';
  }
  const button=(what,label,cls='')=>'<button class="'+cls+'" data-do="'+what+'">'+label+'</button>';
  function overlay(){
    const o=$('overlay'), s=G.state;
    let h='';
    const primary=label=>button('go',label,'primary');
    const levels=button('map','选关　'+G.finished.size+' / 32');
    if(s==='title') {
      h='<div class="cover"><div class="wordmark">8 个世界 <b>32 关</b></div>'+
        '<h1>超级<span>小Q</span></h1><div class="strap">越过浮岛，潜入深海，点亮八座星炉。</div>'+
        '<div class="actions">'+primary(G.unlocked?'继续　'+titleOf(G.unlocked):'开始冒险　▶')+levels+'</div>'+
        '<div class="shortcuts"><kbd>←</kbd><kbd>→</kbd> 移动　<kbd>空格</kbd> 跳跃　<kbd>Shift</kbd> 奔跑 / 火球　<kbd>↓</kbd> 下蹲 / 钻管　<kbd>↑</kbd> 攀爬</div></div>';
    } else if(s==='map'){
      h='<div class="atlas"><header><strong>选择关卡</strong><span>通关 '+G.finished.size+'/32　✦ '+total()+'/96</span>'+button('back','返回　×')+'</header><div class="grid">';
      for(let w=0;w<8;w++){
        h+='<section><div class="region">0'+(w+1)+'　'+SM.regions[w]+'</div>';
        for(let j=0;j<4;j++){
          const i=w*4+j, open=i<=G.unlocked;
          h+='<button data-level="'+i+'" '+(open?'':'disabled')+' class="'+(i===G.unlocked?'here':'')+'">'+titleOf(i)+'<i class="gems">'+(open?badges[G.shards[i]]:'')+'</i><b>'+(G.finished.has(i)?'✓':open?'›':'·')+'</b></button>';
        }
        h+='</section>';
      }
      h+='</div><p>每关三枚星芒，金色代表已收集。选关会开始新一局，保留进度。</p></div>';
    } else if (s==='intro'){
      h='<div class="intro"><small>'+SM.regions[G.level>>2]+'</small><strong>'+titleOf(G.level)+'</strong></div>';
    } else if(['paused','cleared','win','gameover'].includes(s)){
      const labels={paused:['暂停','继续'],cleared:['关卡完成',G.level===31?'查看结局':'下一关'],win:['抵达星核王庭！','返回标题'],gameover:['旅程结束','重试本关']};
      const [title,action]=labels[s];
      h='<div class="card"><small>'+titleOf(G.level)+'</small><h2>'+title+'</h2><p>得分 '+G.score+'　·　最高分 '+G.hi+'</p>'+
        '<p class="gems">'+(s==='win'?'星芒 '+total()+' / 96':badges[G.shards[G.level]])+'</p>'+
        '<div class="actions">'+primary(action)+levels+'</div>'+
        (s==='paused'?'<div class="actions">'+button('restart','重开本关')+button('home','返回标题')+'</div>':'')+'</div>';
    }
    o.innerHTML=h; o.hidden=!h;
  }
  function cam(){G.camMode=1-G.camMode;}
  const actions={go:confirm,back:confirm,map,restart,home};
  $('overlay').addEventListener('click',e=>{
    const btn=e.target.closest('button');
    if(!btn)return;
    if(btn.dataset.level!==undefined)G.start(Number(btn.dataset.level));
    else actions[btn.dataset.do]?.();
  });
  const keys={ArrowLeft:'left',KeyA:'left',ArrowRight:'right',KeyD:'right',ArrowUp:'up',
    KeyW:'up',Space:'jump',KeyK:'jump',ShiftLeft:'run',ShiftRight:'run',KeyX:'run',KeyJ:'run',ArrowDown:'down',KeyS:'down'};
  function clearInput(){held.clear();Object.assign(inp,IDLE);}
  function down(k,id) {
    const actions=k==='up'&&!E.p.climb&&!E.portalAt()?.vine ? ['up','jump'] : [k];
    held.set(id,actions);
    for(const action of actions){
      if(!inp[action]){
        if(action==='jump')inp.jumpPressed=true;
        if(action==='run')inp.firePressed=true;
      }
      inp[action]=true;
    }
  }
  function release(id){
    const actions=held.get(id);
    if(!held.delete(id))return;
    for(const action of actions)inp[action]=[...held.values()].some(keys=>keys.includes(action));
  }
  window.addEventListener('keydown',e=>{
    if(e.ctrlKey||e.metaKey||e.altKey)return;
    if((e.code==='Enter'||e.code==='Space')&&e.target?.tagName==='BUTTON'&&e.target.closest('#overlay'))return;
    if(G.state==='map'){
      if(e.code==='Escape'||e.code==='KeyL')confirm();return;
    }
    if((e.code==='Enter'||e.code==='Space')&&['title','paused','cleared','gameover','win'].includes(G.state)){
      if(!e.repeat)confirm();e.preventDefault();return;
    }
    const k=keys[e.code];
    if(k){e.preventDefault();if(e.repeat)return;if(['play','intro'].includes(G.state))down(k,e.code);return;}
    if(e.repeat)return;
    if(e.code==='KeyP'||e.code==='Escape')pause();
    if(e.code==='KeyL')map();
    if(e.code==='KeyM')mute();
    if(e.code==='KeyC')cam();
    if(e.code==='KeyR')restart();
  });
  window.addEventListener('keyup',e=>release(e.code));
  function suspend(){
    clearInput();
    if(G.state==='play')pause();
    else if(host)remember();
  }
  window.addEventListener('blur',suspend);
  document.addEventListener('visibilitychange',()=>{if(document.hidden)suspend();});
  for (const [id,fn] of Object.entries({bCam:cam,bMute:mute,bPause:pause,bMap:map})) {
    $(id).addEventListener('click',e=>{e.currentTarget.blur();fn();});
  }
  for(const el of document.querySelectorAll('#touch button')){
    const k=el.dataset.k;
    el.addEventListener('pointerdown',e=>{e.preventDefault();el.setPointerCapture(e.pointerId);down(k,e.pointerId);});
    for(const type of ['pointerup','pointercancel','lostpointercapture'])el.addEventListener(type,e=>release(e.pointerId));
  }
  function aim(){
    const p=E.p;
    let lo=E.inRoom()?L.room:0,hi=E.inRoom()?L.w:L.mainEnd;
    if(E.boss?.hp && W.halfW>=8.5) return (L.arena.left+L.arena.right)/2;
    const ahead=Math.min(3.4,W.halfW*0.3)+p.vx*0.095;
    const extent=Math.min(W.halfW-0.6,(hi-lo)/2);
    return THREE.MathUtils.clamp(G.clearCam??p.x+ahead,lo+extent,hi-extent);
  }
  G.focus=()=>{camX=aim();camY=6.25;};
  function camera(dt){
    const p=E.p, home=G.state==='title'||(G.state==='map'&&returnState==='title');
    const cam=W.camera;
    if(home){
      W.cover.visible=true; p.mesh.visible=false;
      W.cover.rotation.y=-0.5+Math.sin(W.time*1.3)*0.14;
      if(cam.aspect<1){
        cam.position.set(7.34+cam.aspect*1.62,5.6,14);cam.lookAt(cam.position.x,2.1,0);
      } else { cam.position.set(6.7,5.2,10.5);cam.lookAt(7.5,4.15,0); }
      return;
    }
    W.cover.visible=false;
    camX+=(aim()-camX)*Math.min(1,dt*8);
    const y=6.3+Math.max(0,p.y-8)*0.69;
    camY+=(y-camY)*Math.min(1,dt*5);
    if(!G.camMode){cam.position.set(camX,camY+2.45,W.dist);cam.lookAt(camX,camY,0);}
    else {cam.position.set(camX-6.8,camY+6,W.dist*0.925);cam.lookAt(camX+0.8,camY-0.2,0);}
  }
  function advance(dt,input){
    if(G.state==='play'){
      const n=Math.max(1,Math.ceil(dt*120));
      for(let i=0;i<n && G.state==='play';i++){
        E.step(dt/n,input);input.jumpPressed=input.firePressed=false;
      }
      if(G.state==='play'){
        G.time-=dt*2;
        if(G.time<=100&&!G.hurried){G.hurried=true;G.musicSpd=1.35;A.sfx.hurry();A.setSpeed(1.35);}
        if(G.time<=0){G.time=0;E.die();}
      }
    } else if(G.state==='dying'){
      E.step(dt,IDLE);G.timer-=dt;
      if(G.timer<=0){
        if(--G.lives<=0){state('gameover');A.sfx.gameover();}
        else {E.setPower(0);loadLevel(G.level,true);intro();}
      }
    } else if(G.state==='clear')E.step(dt,IDLE);
    else if(G.state==='intro'){
      G.timer-=dt;if(G.timer<=0){state('play');G.playMusic();}
    } else if(G.state==='tally'){
      if(G.time>0) {
        const n=Math.min(Math.ceil(G.time),Math.ceil(dt*320));G.time=Math.max(0,G.time-n);G.addScore(n*20);A.sfx.tick();
      } else if((G.timer-=dt)<=0){
        G.finished.add(G.level);G.unlocked=Math.max(G.unlocked,Math.min(31,G.level+1));remember();state('cleared');
      }
    }
    if(noticeTime>0 && (noticeTime-=dt)<=0)notice('',0);
    input.jumpPressed=input.firePressed=false;
  }
  // Sleep on static overlays. Redraw on resize or a state transition.
  let pendingFrame=false;
  const idle=()=>['paused','map','gameover','win','cleared'].includes(G.state);
  function wake(){
    if(pendingFrame || document.hidden || G.state==='boot')return;
    pendingFrame=true; requestAnimationFrame(frame);
  }
  window.addEventListener('resize',wake);
  document.addEventListener('visibilitychange',wake);
  function frame(t){
    pendingFrame=false;
    if(document.hidden)return;
    if(!idle())wake();
    if(G.state==='title' && t-last<31 && !W.resizePending)return;
    const dt=Math.min(0.05,(t-last)/1000||0);last=t;
    G.tick(dt);
  }
  G.tick=function(dt){
    if(idle()&&!W.resizePending)return;
    W.resizePending=false;if(dt>0)advance(dt,inp);camera(dt);W.update(dt,camX,E.p.y);W.render();hud();
  };
  function boot(){
    if(G.state!=='boot')return;
    try{T.init();W.init($('c'));}
    catch(error){$('overlay').textContent='无法启动 WebGL，请使用支持硬件加速的浏览器。';console.error(error);return;}
    E.init();restore();home();G.tick(0);
  }
  if(window.LT?.register){
    LT.register({open(options){host=options;boot();},suspend,dispose(){suspend();A.stopMusic();}});
  } else window.addEventListener('DOMContentLoaded',boot);
})();
