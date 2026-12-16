// Campaign, local progress, controls and camera. All coordinates use tile units.
(function(){
  const SM=window.SM, {W,E,T,t,audio:A}=SM;
  const $=id=>document.getElementById(id);
  const G=SM.G={state:'boot',level:0,score:0,coins:0,lives:3,time:400,hi:0,camMode:0,
    timer:0,clearCam:null,musicSpd:1,hurried:false,checkpoint:0,unlocked:0,finished:new Set()};
  const IDLE={up:false,left:false,right:false,jump:false,run:false,down:false,jumpPressed:false,firePressed:false};
  const inp=SM.input={...IDLE}, held=new Map();
  const titleOf=i=>SM.levelNames[i].slice(6)+'　'+t(SM.routes[i][0]);
  let L,camX=8,camY=6.3,save,entry,returnState='title',last=0;
  const storage='sm3d_v2';
  const valid=i=>Number.isInteger(i)&&i>=0&&i<SM.levels.length;
  G.records=Array(32).fill(null);
  const duration=cs=>Math.floor(cs/6000)+t('分',':')+(cs%6000/100).toFixed(2).padStart(5,'0')+t('秒','');
  function restoreRecords(list){
    if(!Array.isArray(list))return;
    for(const [i,r] of list.slice(0,32).entries()){
      if(Number.isSafeInteger(r?.cs)&&r.cs>0&&r.cs<1e8&&Number.isSafeInteger(r.score)&&r.score>=0)
        G.records[i]={cs:r.cs,score:r.score};
    }
  }
  function finishRecord(){
    const last=G.records[G.level],score=G.score-entry.score,cs=Math.max(1,Math.round(G.elapsed*100));
    G.result={score,cs,fast:!last||cs<last.cs,high:!last||score>last.score};
    G.records[G.level]={cs:Math.min(last?.cs??Infinity,cs),score:Math.max(last?.score??0,score)};
  }
  G.runMask=0;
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
      SM.lang=host.progress.language==='en'?'en':'zh';
      restoreShards(host.progress.shards);restoreRecords(host.progress.records);
      G.hi=hi; G.unlocked=open; G.finished=new Set(done.filter(valid)); A.setMuted(muted);
      return;
    }
    try {
      G.hi=Number(localStorage.getItem('sm3d_hi'))||0;
      const data=JSON.parse(localStorage.getItem(storage)||'{}');
      SM.lang=data.language==='en'?'en':'zh';
      restoreShards(data.shards);restoreRecords(data.records);
      if(valid(data.open)) G.unlocked=data.open;
      if(Array.isArray(data.done)) G.finished=new Set(data.done.filter(valid));
      A.setMuted(!!data.muted);
    } catch {}
  }
  function remember(languageChanged=false){
    const data={open:G.unlocked,done:[...G.finished],muted:A.muted,shards:G.shards};
    if(host){
      // Background saves from a second window must not revert an explicit language choice.
      if(languageChanged)data.language=SM.lang;
      host.saveProgress({...data,hi:G.hi,records:G.records.map(r=>r||{cs:0,score:0})});
    }else try {
      localStorage.setItem(storage,JSON.stringify({...data,language:SM.lang,records:G.records}));
    }catch{}
  }
  G.addScore=n=>{
    G.score+=n;
    if(G.score>G.hi){ G.hi=G.score;if(host)return;try{localStorage.setItem('sm3d_hi',String(G.hi));}catch{} }
  };
  G.takeShard=it=>{
    const bit=1<<it.slot;
    if(G.runMask&bit)return;
    G.runMask|=bit;
    const fresh=!(G.shards[G.level]&bit);
    if(fresh){G.shards[G.level]|=bit;remember();}
    const full=G.runMask===7,points=full?3600:1200;
    G.addScore(points);
    if(full)W.ribbons(it.x,it.y);
    A.sfx.shard(full); W.spark(it.x,it.y,0xffdc73,16,5);
    W.popup(it.x,it.y+1,'+'+points,'#ffe06a');
    notice(fresh&&total()===96?t('星芒收集完成　96 / 96','All stars collected · 96 / 96'):full?t('本轮星芒已集齐！','All three stars this run!'):(fresh?t('新星芒','New star'):t('重拾','Star reclaimed'))+'　'+marks[G.runMask],1.5);
  };
  G.addCoin=()=>{if(++G.coins===100){G.coins=0;G.addLife();A.sfx.oneup();}};
  G.addLife=()=>G.lives++;
  G.themeMusic=()=>E.inRoom()?'vault':E.boss?.hp?'guard':
    ({snow:'sky',storm:'sky',dusk:'sky',shore:'over'})[L.theme]||L.theme;
  G.musicSpeed=()=>G.musicSpd;
  G.playMusic=()=>A.music(E.p.star>0?'star':G.themeMusic(),G.musicSpd);
  const snapshot=x=>({x,mask:G.runMask,score:G.score,coins:G.coins,lives:G.lives,power:E.p.power});
  G.savePoint=x=>{
    if(x<=G.checkpoint)return;
    save=snapshot(x); G.checkpoint=x;
    notice(t('复活灯已点亮','Checkpoint reached'),1.7);
  };
  function loadLevel(i,resume=false) {
    G.level=i; L=SM.levels[i]();
    G.runMask=resume?save.mask:0;
    W.buildLevel(L); E.loadLevel(L);
    if(!resume) {
      G.elapsed=0;G.result=null;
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
  function languageLabels(){
    document.documentElement.lang=t('zh-CN','en');
    document.title=t('超级小Q','Super Q');
    text('language',t('English','简体中文'));
    text('bLang',t('EN','中'));
    $('bLang').title=$('language').textContent;
    text('bestLabel',t('最高','Best'));text('timerLabel',t('时间','Time'));
    text('bMap',t('选关','Map'));text('bCam',t('视角','View'));text('bPause',t('暂停','Pause'));
    text('runLabel',t('跑','Run'));text('jumpLabel',t('跳','Jump'));
    $('shards').title=t('本轮星芒','Stars this run');
  }
  function language(){
    SM.lang=SM.lang==='zh'?'en':'zh';
    languageLabels();notice('',0);overlay();hud();remember(true);
  }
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
    const collected=G.runMask;
    if(shownMask!==collected){
      shownMask=collected;
      $('shards').innerHTML=badges[collected];
    }
    text('lives','× '+G.lives);text('time',String(Math.ceil(G.time)));
    text('bMute',A.muted?t('声音关','Sound off'):t('声音开','Sound on'));
    $('time').classList.toggle('hurry',G.hurried);
    if(!L) return;
    const b=E.boss;
    const tell=SM.attacks;
    text('guard', b?.hp ? t(SM.guardNames[b.rank])+(b.final?' Ⅱ  ':'   ')+'◆'.repeat(b.hp)+'◇'.repeat(b.max-b.hp)
      +(b.phase==='warn'?'　⚠ '+t(tell[b.attack]):''):'');
    const p=E.p;
    let tip='';
    if(G.state==='play'&&!b?.hp){
      const gate=E.portalAt();
      if(p.transit)tip='';
      else if(p.climb||gate?.vine)tip=t('↑ 攀爬　↓ 下滑　← → 离开','↑ Climb　↓ Slide　← → Leave');
      else if(gate?.side)tip=t('按住 → 进入横管','Hold → to enter the side pipe');
      else if(gate)tip=gate.kind==='in'?t('↓ 进入密室','↓ Enter bonus room'):gate.kind==='skip'?t('↓ 跳关至 ','↓ Warp to ')+titleOf(gate.to):t('↓ 返回主路','↓ Return to the main route');
      else if(p.onGround && L.portals.some(a=>!a.side&&!a.vine&&Math.abs(p.x-a.x)<1.4&&Math.abs(p.y-a.y)<0.03))tip=t('移到管口中心','Stand in the middle of the pipe');
      else if(E.inRoom()) tip=L.cloud?t('云顶花园 · 沿浮台收集金币，右侧返回','Sky Garden · Follow the coins to the right exit'):t('密室　·　沿金币向右找到出口','Bonus room · Follow the coins to the right');
      else tip=t(L.intro.find(h=>p.x>=h.x-1.6 && p.x<h.x+5.6)?.text||'');
    }
    if(G.state==='play' && b?.hp){
      const node=E.liveSwitch(b);
      tip=node?t('踩核心或跳碰青色晶体　','Stomp the core or touch the crystal ')+(node.x>p.x?'→':'←')+'  '+b.circuit+'/'+b.nodes.length:t('跳踩发光核心 · 首轮攻击后晶体亮起','Stomp the core · Crystals light up after the first attack');
    }
    text('tip',tip);
    const ratio=E.inRoom()?L.portals[0].x:p.x;
    $('bar').style.transform='scaleX('+Math.min(1,ratio/L.flagX).toFixed(3)+')';
  }
  const button=(what,label,cls='')=>'<button class="'+cls+'" data-do="'+what+'">'+label+'</button>';
  function overlay(){
    const o=$('overlay'), s=G.state;
    $('language').hidden=!['title','paused','cleared','win','gameover'].includes(s);
    let h='';
    const primary=label=>button('go',label,'primary');
    const levels=button('map',t('选关　','Courses ')+G.finished.size+' / 32');
    if(s==='title') {
      h='<div class="cover"><div class="wordmark">'+t('8 个世界','8 WORLDS')+' <b>'+t('32 关','32 COURSES')+'</b></div>'+
        '<h1>'+t('超级','Super ')+'<span>'+t('小Q','Q')+'</span></h1><div class="strap">'+
        t('越过浮岛，潜入深海，点亮八座星炉。','Cross the sky, dive deep and light the eight star forges.')+'</div>'+
        '<div class="actions">'+primary(G.unlocked?t('继续　','Continue ')+titleOf(G.unlocked):t('开始冒险　▶','Start　▶'))+levels+'</div>'+
        '<div class="shortcuts"><kbd>←</kbd><kbd>→</kbd> '+t('移动','Move')+'　<kbd>'+t('空格','Space')+
        '</kbd> '+t('跳跃','Jump')+'　<kbd>Shift</kbd> '+t('奔跑','Run')+'　<kbd>J</kbd> '+t('火球','Fire')+
        '　<kbd>↓</kbd> '+t('下蹲 / 钻管','Duck / Enter pipe')+'　<kbd>↑</kbd> '+t('攀爬','Climb')+'</div></div>';
    } else if(s==='map'){
      h='<div class="atlas"><header><strong>'+t('选择关卡','Courses')+'</strong><span>'+t('通关 ','Cleared ')+G.finished.size+'/32　✦ '+total()+'/96</span>'+button('language',t('EN','中'))+button('back',t('返回　×','Back ×'))+'</header><div class="grid">';
      for(let w=0;w<8;w++){
        h+='<section><div class="region">0'+(w+1)+'　'+t(SM.regions[w])+'</div>';
        for(let j=0;j<4;j++){
          const i=w*4+j, open=i<=G.unlocked;
          const r=open&&G.records[i];
          const record=r?'<span class="record">'+duration(r.cs)+'　'+r.score+t(' 分',' pts')+'</span>':'';
          h+='<button data-level="'+i+'" '+(open?'':'disabled')+' class="'+(i===G.unlocked?'here':'')+'">'+titleOf(i)+'<i class="gems">'+(open?badges[G.shards[i]]:'')+'</i><b>'+(G.finished.has(i)?'✓':open?'›':'·')+'</b>'+record+'</button>';
        }
        h+='</section>';
      }
      h+='</div><p>'+t('金色星芒代表已收藏。下方为最快用时和单关最高分。选关会开始新一局。',
        'Gold stars are yours to keep. Times and scores show personal bests. Picking a course starts a new run.')+'</p></div>';
    } else if (s==='intro'){
      h='<div class="intro"><small>'+t(SM.regions[G.level>>2])+'</small><strong>'+titleOf(G.level)+'</strong></div>';
    } else if(['paused','cleared','win','gameover'].includes(s)){
      const labels={paused:[t('暂停','Paused'),t('继续','Resume')],cleared:[t('关卡完成','Course clear'),G.level===31?t('查看结局','See finale'):t('下一关','Next course')],win:[t('抵达星核王庭！','Star Citadel reached!'),t('返回标题','Title screen')],gameover:[t('旅程结束','Game over'),t('重试本关','Retry')]};
      const [title,action]=labels[s];
      const r=G.result;
      const result=s==='cleared'&&r?'<p class="result">'+t('单关 ','Course ')+r.score+t(' 分',' pts')+(r.high?' <b>'+t('新高','New best')+'</b>':'')+
        '　'+duration(r.cs)+(r.fast?' <b>'+t('最快','Fastest')+'</b>':'')+'</p>':'';
      h='<div class="card"><small>'+titleOf(G.level)+'</small><h2>'+title+'</h2><p>'+t('得分 ','Score ')+G.score+'　·　'+t('最高分 ','Best ')+G.hi+'</p>'+result+
        '<p class="gems">'+(s==='win'?t('星芒 ','Stars ')+total()+' / 96':t('本轮 ','This run ')+badges[G.runMask]+t('　收藏 ','　Saved ')+badges[G.shards[G.level]])+'</p>'+
        '<div class="actions">'+primary(action)+levels+'</div>'+
        (s==='paused'?'<div class="actions">'+button('restart',t('重开本关','Restart'))+button('home',t('返回标题','Title screen'))+'</div>':'')+'</div>';
    }
    o.innerHTML=h; o.hidden=!h;
  }
  function cam(){G.camMode=1-G.camMode;}
  const actions={go:confirm,back:confirm,map,restart,home,language};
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
    if(k){
      e.preventDefault();if(e.repeat)return;
      if(['play','intro'].includes(G.state)){
        if(e.code==='KeyJ')inp.firePressed=true;
        down(k,e.code);
      }
      return;
    }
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
  for (const [id,fn] of Object.entries({language,bLang:language,bCam:cam,bMute:mute,bPause:pause,bMap:map})) {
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
        G.elapsed+=dt/n;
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
        finishRecord();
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
    restore();languageLabels();
    try{T.init();W.init($('c'));}
    catch(error){$('overlay').textContent=t('无法启动 WebGL，请使用支持硬件加速的浏览器。','WebGL could not start. Please enable hardware acceleration.');console.error(error);return;}
    E.init();home();G.tick(0);
  }
  if(window.LT?.register){
    LT.register({open(options){host=options;boot();},suspend,dispose(){suspend();A.stopMusic();}});
  } else window.addEventListener('DOMContentLoaded',boot);
})();
