// Shared silhouettes are instanced. Only nearby moving props need per-frame work.
(function(){
  const {M,W,T}=window.SM, {box,sphere,cyl,torus,cone}=M.G, add=M.add;
  const solid=color=>new THREE.MeshStandardMaterial({color,roughness:0.63});
  const light=color=>new THREE.MeshBasicMaterial({color,toneMapped:false});
  const palette={
    // sky, horizon, abyss, turf, near and far ridges
    over: ['#318ce7','#96e2ff','#fff8cb',0x7acb42,0x61be88,0x65acc5],
    shore:['#2785df','#8de5ef','#ffda93',0xffcd72,0x4abfa9,0x64b5d5],
    sky:  ['#4975df','#a7d5ff','#ffebcf',0xffefa3,0x80bedf,0xa5ccff],
    dusk: ['#5b52ac','#ff9a87','#ffdc99',0xe8ae65,0x785991,0xb67295],
    snow: ['#418fd4','#bfe4ff','#fff1f1',0xe2ffff,0x74adcc,0x87a5cf],
    storm:['#192563','#6c5cb1','#f3acc3',0x90d3ff,0x37376e,0x494280],
    under:['#101635','#2d427f','#1b204a',0x6a98c0,0x24325a,0x324479],
    sea:  ['#2dbecb','#1164a0','#072855',0x5cdabb,0x0f6789,0x1983a5],
    keep: ['#1b1838','#913852','#fd854d',0x96716e,0x34203c,0x572440],
  };
  function cover(){
    const g=new THREE.Group(), hero=M.player();
    g.add(hero);hero.scale.setScalar(3.2);
    hero.userData.arms[1].rotation.z=2.32; hero.userData.arms[0].rotation.x=-0.66;
    hero.userData.legs[1].rotation.x=0.24;
    add(g,cyl,solid(0x15506a),0,-0.54,0,1.74,0.78,1.74);
    add(g,cyl,solid(0xffc444),0,-0.15,0,1.83,0.29,1.83).receiveShadow=true;
    add(g,cyl,light(0x68fff2),0,-0.54,0,1.75,0.075,1.75);
    for(let i=0;i<10;i++){
      const a=i*Math.PI/5;
      add(g,box,solid(0x16637b),Math.sin(a)*1.77,-0.34,Math.cos(a)*1.77,0.38,0.38,0.34).rotation.y=a;
    }
    for(const [x,y,z,r] of [[-2.05,1.5,-0.35,1.05],[1.8,3.9,0.1,1.4],[2.54,2.75,-0.2,0.88]]){
      const coin=M.coin();coin.position.set(x,y,z); coin.scale.setScalar(r);coin.rotation.z=-0.22;g.add(coin);
    }
    return g;
  }

  function build(L,g,ground){
    const kind=L.theme, [,,base,turf,near,far]=palette[kind];
    const sea=kind==='sea', keep=kind==='keep', mine=kind==='under', snow=kind==='snow';
    const high=['sky','storm'].includes(kind);
    let seed=123+L.index*963;
    const random=()=> (seed=(seed*16807)%2147483647)/2147483647;
    const batches=new Map();
    function put(geo,color,x,y,z,w,h=w,d=w,angle=0,glow=false){
      const key=geo.id*2+Number(glow);
      if(!batches.has(key))batches.set(key,{geo,glow,entries:[]});
      batches.get(key).entries.push([color,x,y,z,w,h,d,angle]);
    }
    for(const [x,y] of ground) if(y===L.G-1) {
      put(box,turf,x+0.5,1.91,-1.5,1,0.2,4.04);
      put(box,turf,x+0.5,1.78,-1.5,0.49+random()*0.38,0.085,4.04);
    }
    const low=new THREE.SphereGeometry(1,14,10);
    const hill=(x,y,z,r,h,col)=>put(low,col,x,y,z,r,h,r*0.43);
    const tower=(x,z,h,col)=>{
      put(box,col,x,h/2-1,z,4,h+2,3);
      for(let i=-1;i<=1;i++) put(box,col,x+1.43*i,h+0.38,z,1.08,0.8,3);
      for(let j=2;j<h-1;j+=3)for(const k of [-1,1])
        put(box,0xff9858,x+k*0.85,j,z+1.51,0.3,1,0.08,0,true);
    };
    const ocean=kind==='shore'||kind==='dusk';
    const floor=keep?1.42:ocean?0.5:-4.5;
    add(g,box,light(keep?0xff5229:ocean?0x289ec7:high?base:near),L.w/2,floor-0.5,-20,L.w+120,1,keep?42:36).castShadow=false;
    for(let x=-45;x<L.w+48;x+=5+random()*4) {
      const h=5+random()*9;
      if(keep){
        tower(x,-21-random()*6,h,far);
        if(random()<0.62)tower(x+4,-11,h*0.66,near);
        for(let i=0;i<12;i++)put(low,0xffbc4a,x+random()*7,1.46,-random()*19,random()*0.91,0.034,0.15,0,true);
      } else if(mine){
        put(box,near,x,5,-10,2.7,22,2);
        for(const k of [-1,1]){
          put(cone,far,x+3,6+k*6,-8,1.2,4+random()*6,1.2,k===1?Math.PI:0);
          put(cone,0x4de3ee,x+k*0.48,2.3,-5,0.46,2.5,0.62,-k*0.44);
        }
        put(cyl,0x323154,x,11,-5,0.044,7,0.044);
        put(low,0xffd580,x,7.5,-5,0.23,0.38,0.23,0,true);
      } else if(sea){
        hill(x,-3,-16,6,h,far);
        for(let k=0;k<3;k++){
          const r=x+random()*7;
          for(let i=0;i<4;i++)put(low,k===0?0xe07f97:0x22ab99,r+(i-1.5)*0.42,1.24,-6-k,0.29,1.55+random()*2.3,0.3,(1.5-i)*0.34);
        }
        for(let i=0;i<10;i++)put(torus,0x69cbde,x+random()*9,1+random()*12,-4-random()*5,0.05+random()*0.12,0.11,0.07,0,true);
      } else {
        const z=-23-random()*8;
        put(cone,far,x,h*0.5-4,z,8,h+8,6);
        if(snow||high) put(cone,0xf8fafe,x,h-(h+8)*0.13+0.06,z,2.18,(h+8)*0.26,1.63);
        if(!high) hill(x+2,-2,-12,5+random()*4,4+random()*(ocean?3:6),near);
        const cloudY=(high&&random()<0.5?0:8)+random()*5;
        for(let i=0;i<4;i++)hill(x+i*1.05,cloudY-(i-1.5)**2*0.22,-10,1.32,1.1-random()*0.56,kind==='storm'?0x9b91cc:0xffffff);
        if(!high && !ocean && x>=0 && x<L.mainEnd && W.tileAt(Math.floor(x),1)){
          for(let j=0;j<3;j++)hill(x+j*0.58,2.04,-2.85,0.55,0.45+random()*0.66,snow?0xe5fcff:0x49b462);
          for(let j=0;j<4;j++)put(low,j%2?0xffffff:0xffdc5d,x+j*0.38,2.36,-2.4,0.097);
        }
      }
    }
    if(!mine&&!sea&&!keep){
      for(let x=8;x<L.w+12;x+=23+random()*18){
        if(high||ocean) {
          put(low,kind==='dusk'?0xffcd73:0xff825f,x,7.6,-14,1.36,1.62,1.36);
          put(low,0xffedb2,x,7.6,-14,1.37,0.59,1.37);
          put(cyl,0x86534b,x,5.52,-14,0.45,0.6,0.45);
          for(const k of [-1,1])put(cyl,0x4e5377,x+k*0.36,6,-14,0.036,0.93,0.036);
        } else {
          put(cyl,0xffedbe,x,2.8,-8,1.03,4.8,1.03);
          put(cone,snow?0x329bb9:0xe36742,x,6,-8,1.38,1.95,1.38);
          for(let j=0;j<4;j++){
            const a=j*Math.PI/2+0.5;
            put(box,0xffffe7,x-Math.sin(a)*1.42,5.3+Math.cos(a)*1.42,-6.88,0.43,2.6,0.14,a);
          }
          put(low,0x915f41,x,5.3,-6.74,0.26);
        }
      }
    }
    const tmp=new THREE.Object3D(), color=new THREE.Color();
    for(const {geo,glow,entries} of batches.values()){
      const batch=new THREE.InstancedMesh(geo,glow?light(0xffffff):solid(0xffffff),entries.length);
      entries.forEach(([c,x,y,z,w,h,d,a],i)=>{
        tmp.position.set(x,y,z);tmp.scale.set(w,h,d);tmp.rotation.z=a;tmp.updateMatrix();
        batch.setMatrixAt(i,tmp.matrix);batch.setColorAt(i,color.set(c));
      });
      batch.receiveShadow=geo===box&&!glow;g.add(batch);
    }
    const lamps=L.checkpoints.map(x=>{
      add(g,cyl,solid(0x1a516d),x,3,-0.72,0.065,2,0.065);
      add(g,torus,solid(0xffd44b),x,4.14,-0.72,0.41);
      return add(g,box,light(0xe4f6ff),x,4.14,-0.72,0.4,0.4,0.4);
    });
    const markers=L.portals.map(a=>{
      const color=light(a.kind==='skip'?0xfb89ff:0xffd348), tip=new THREE.Group();g.add(tip);
      add(g,torus,color,a.x,a.y-0.19,0,0.96,0.96,0.66).rotation.x=Math.PI/2;
      for(const s of [-1,1])add(tip,box,color,s*0.16,0,0,0.43,0.12,0.12).rotation.z=s*0.56;
      tip.position.set(a.x,a.y+1,0.4);return tip;
    });
    const vents=L.vents.map(v=>{
      const grate=add(g,cyl,light(0x422941),v.x,v.y+0.03,0,0.46,0.08,0.46);
      const fire=new THREE.Group();g.add(fire);fire.position.set(v.x,v.y,0);
      add(fire,cone,light(0xff5d20),0,0.5,0,0.46,1,0.46);
      add(fire,cone,light(0xffed6d),0,0.34,0.23,0.28,0.68,0.26);
      return {v,grate,fire};
    });
    const danger=add(g,torus,light(0xff5535),0,2.1,0,1.18,0.51,0.38);
    danger.rotation.x=Math.PI/2;
    const shadow=add(g,new THREE.PlaneGeometry(1.3,0.78),
      new THREE.MeshBasicMaterial({map:T.k.shadowBlob,transparent:true,depthWrite:false}));
    shadow.rotation.x=-Math.PI/2;shadow.castShadow=false;
    const introBlocks=[7,8,9].map(x=>W.tileAt(x,5)?.mesh).filter(Boolean);
    return t=>{
      const {E,G}=SM, p=E.p, b=E.boss;
      const home=W.cover.visible;
      for(const block of introBlocks)block.visible=!home;
      if(home) {
        const hero=W.cover.children[0];
        hero.userData.head.rotation.z=0.08*Math.sin(t*1.7);
        hero.userData.arms[1].rotation.z=2.35+Math.sin(t*3.6)*0.24;
        W.cover.position.set(7.34+Math.min(3.45,W.camera.aspect*1.62),2.04+Math.sin(t*1.8)*0.055,2.12);
        for(const item of W.cover.children.slice(-3))item.rotation.y=t*1.5+item.position.x;
      }
      lamps.forEach(o=>{
        o.material.color.set(o.position.x<=G.checkpoint?0x3affbc:0xe4f6ff);
        o.rotation.set(0,t*1.8,Math.PI/4);
      });
      markers.forEach((o,i)=>o.position.y=L.portals[i].y+0.91+Math.sin(5*t)*0.16);
      for(const {v,grate,fire} of vents){
        fire.visible=v.height>0;
        fire.scale.y=v.height||0.001;
        grate.material.color.set(v.warning?(Math.sin(t*32)>0?0xff4d15:0xffde5a):0x311b34);
      }
      danger.visible=!!b?.hp && b.attack==='leap' && b.phase!=='rest';
      if(danger.visible)danger.position.x=b.target;
      let floor=-1;
      for(let y=Math.floor(p.y)-1;y>=0;y--)if(W.tileAt(Math.floor(p.x),y)){floor=y+1;break;}
      for(const f of E.lists.plats)if(f.mesh.visible&&f.x<=p.x&&p.x<=f.x+f.w&&f.y<=p.y+0.01)floor=Math.max(floor,f.y);
      shadow.visible=!home && floor>=0 && p.state==='play'&&!p.transit;
      shadow.position.set(p.x,floor+0.027,0);
      shadow.material.opacity=Math.max(0.35,1-0.07*(p.y-floor));
    };
  }
  SM.scenery={palette,cover,build};
})();
