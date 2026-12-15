// 关卡数据：用构建器 API 描述，h 表示"离地面高度（格）"
(function () {
  const SM = (window.SM = window.SM || {});
  const G = 2;   // 地面厚度（格）
  const H = 15;  // 关卡总高度（格）

  function LB(w, theme) {
    this.w = w; this.H = H; this.G = G; this.theme = theme || 'over';
    this.t = new Array(w * H).fill(null);
    this.pipes = []; this.items = []; this.enemies = []; this.plats = [];
    this.flagX = w - 20; this.castleX = w - 14; this.startX = 3.5;
  }
  LB.prototype.set = function (c, ty, tile) { if (c >= 0 && c < this.w && ty >= 0 && ty < H) this.t[ty * this.w + c] = tile; };
  LB.prototype.get = function (c, ty) { return c >= 0 && c < this.w && ty >= 0 && ty < H ? this.t[ty * this.w + c] : null; };
  LB.prototype.ground = function (x0, x1) { for (let c = x0; c <= x1; c++) for (let ty = 0; ty < G; ty++) this.set(c, ty, { type: 'ground' }); };
  LB.prototype.brick = function (x, h, content) { this.set(x, G + h, { type: 'brick', content: content || null }); };
  LB.prototype.q = function (x, h, content) { this.set(x, G + h, { type: 'q', content: content || 'coin' }); };
  LB.prototype.hard = function (x, h) { this.set(x, G + h, { type: 'hard' }); };
  LB.prototype.row = function (type, x0, x1, h, content) { for (let x = x0; x <= x1; x++) this[type](x, h, content); };
  LB.prototype.pipe = function (x, h) {
    for (let i = 0; i < h; i++) { this.set(x, G + i, { type: 'pipe' }); this.set(x + 1, G + i, { type: 'pipe' }); }
    this.pipes.push({ x, h });
  };
  LB.prototype.coin = function (x, h) { this.items.push({ kind: 'coin', x: x + 0.5, y: G + h }); };
  LB.prototype.coinRow = function (x0, x1, h) { for (let x = x0; x <= x1; x++) this.coin(x, h); };
  LB.prototype.coinArc = function (x0, n, h) { for (let i = 0; i < n; i++) this.coin(x0 + i, h + Math.round(Math.sin((i / (n - 1)) * Math.PI) * 2)); };
  LB.prototype.goomba = function (x) { this.enemies.push({ kind: 'goomba', x, y: G }); };
  LB.prototype.koopa = function (x) { this.enemies.push({ kind: 'koopa', x, y: G }); };
  // 阶梯：dir=1 递增，dir=-1 递减
  LB.prototype.stairs = function (x, n, dir) {
    for (let i = 0; i < n; i++) for (let j = 0; j <= i; j++) this.hard(dir > 0 ? x + i : x + n - 1 - i, j);
  };
  LB.prototype.platform = function (x, h, w, range, speed) { this.plats.push({ x, y: G + h, w, range, speed }); };
  LB.prototype.ceil = function (x0, x1, h) { for (let c = x0; c <= x1; c++) this.set(c, G + h, { type: 'ceil' }); };
  LB.prototype.flag = function (x) { this.flagX = x; this.hard(x, 0); };
  LB.prototype.castle = function (x) { this.castleX = x; };
  SM.LB = LB;

  // Each letter is a hand placed obstacle phrase. | marks a safe checkpoint.
  // The two digits address a course, never a random seed.
  SM.regions = ['晨风原野','珊瑚海岸','浮空群岛','赤铜矿脉','落日港湾','霜星高地','雷鸣天际','余烬王国'];
  const routes = [
    ['风车小径','over', 'OPUG|ASB'],
    ['灯火矿道','under','BOC|TPSG'],
    ['棉花云梯','sky',  'AGUC|TOSA'],
    ['炉心门廊','keep', 'GPT|CGB'],

    ['潮汐阶地','shore','OPBH|GUST'],
    ['浅海花园','sea',  'abuc|daeb'],
    ['礁石栈道','shore','PBAC|SHTG'],
    ['涨潮闸门','keep', 'SVC|POTG'],

    ['信风航站','sky',  'MCUA|KGBT'],
    ['萤石回廊','under','HOTP|GCBH'],
    ['薄云踏板','sky',  'FAKT|MCUSG'],
    ['空中熔炉','keep', 'CTVB|KHS'],

    ['铜轨隧道','under','BGDC|HTUPK'],
    ['支流迷宫','sea',  'ecua|dfbec'],
    ['断桥快车','over', 'TSHK|BFDCM'],
    ['焰轮工坊','keep', 'VBGL|TSDV'],

    ['落日飞渡','shore','AFPHU|KMDB'],
    ['沉船航道','sea',  'cfeub|gahdf'],
    ['塔顶来信','dusk', 'HMDJT|PUSKF'],
    ['晚钟堡垒','keep', 'GVLD|BHVCJ'],

    ['星霜雪坡','snow', 'BASPU|HTKDF'],
    ['极夜洋流','sea',  'dhgfc|beuah'],
    ['水晶天井','under','CMHTD|FUKJS'],
    ['冰火之门','keep', 'TCJV|KDLVH'],

    ['天际浮标','sky',  'KDMFU|CJHTK'],
    ['回声钟楼','dusk', 'JHSTC|BUDKMH'],
    ['雷云接力','storm','FJUCK|MDJFST'],
    ['脉冲要塞','keep', 'LVJD|FCKVB'],

    ['逆流海沟','sea',  'ghfue|cdhfgb'],
    ['悬日天梯','storm','KTHMF|DJUCJK'],
    ['最后一班车','dusk','FJDUHK|MCJSTF'],
    ['星核王庭','keep', 'JVKLD|FCVLJH'],
  ];
  SM.levelNames = routes.map((_,i) => 'WORLD ' + (1 + (i >> 2)) + '-' + (1 + i % 4));
  SM.routes = routes;
  const spans = { D:22, C:18, F:21, J:22, L:20, S:20, K:21, G:16, V:18, P:19, a:16, u:16 };
  const span = ch => ch === '|' ? 13 : (spans[ch] || 18);

  function course(index) {
    const [name, theme, route] = routes[index], region = index >> 2;
    const sea = theme === 'sea', keep = theme === 'keep';
    const end = 16 + [...route].reduce((x,ch) => x + span(ch), 0);
    const goal = end + (keep ? 26 : 11), room = goal + 33;
    const b = new LB(route.includes('U') || route.includes('u') ? room + 29 : goal + 17, theme);
    Object.assign(b, {index, region, name, goal, mainEnd:goal + 17, room:0, portals:[], vents:[], checkpoints:[], intro:[]});
    b.ground(0, b.mainEnd - 1);
    if (theme === 'under') b.ceil(0, goal-7, 10);
    if (sea) b.ceil(0, goal-6, 10);
    let x = 0;
    const hole = (offset,w) => {
      for (let c = x + offset; c < x + offset + w; c++) for (let y=0; y<G; y++) b.set(c,y,null);
    };
    const mob = (d,kind='goomba',height=0,range=2) =>
      b.enemies.push({kind, x:x+d+0.5, y:G+height, range});
    const pad = (d,h,w,mode='slide',range=0,speed=1) => {
      b.plats.push({x:x+d,y:G+h,w,mode,range,speed});
    };
    const stack = (d,w,h,base=0) => {
      for (let i=0; i<h; i++) b.row('hard',x+d,x+d+w-1,base+i);
    };
    const hint = (at,text) => b.intro.push({x:at, text});
    const block = (d,h,item) => b.q(x+d,h,item);
    const coins = (d,n,h) => b.coinRow(x+d,x+d+n-1,h);
    const pipe = (d,h) => b.pipe(x+d,h);
    const arch = (d,n,h) => b.coinArc(x+d,n,h);
    const hazard = d => b.vents.push({x:x+d+0.5,y:G+(d===11?2:0),period:3.9-region*0.13,offset:d*0.3});
    const checkpoint = d => b.checkpoints.push(x+d+0.5);
    const npc = region > 1 ? 'hopper' : 'goomba';
    const gap = region < 2 ? 2 : region < 5 ? 3 : 4;
    if (sea) {
      coins(4,4,2); block(10,4,'power'); hint(3,'点按跳跃上浮 · 按住 ↓ 下潜');
    } else {
      b.brick(7,3); block(8,3,'power'); b.brick(9,3); coins(11,3,1);
      if (index === 0) hint(3,'按住跳得更高 · 从下方顶亮金色方块');
      if (theme === 'snow') hint(3,'雪地会滑 · 反向按键刹车');
      if (keep) hint(3,'避开熔岩 · 抵达守卫前会点亮复活灯');
    }
    x=16;
    for (const ch of route) {
      switch (ch) {
        case '|':
          checkpoint(3); block(7,3,'power'); coins(9,3,sea ? 3 : 1); break;
        case 'O': // Low road, then an optional high shelf.
          mob(5); b.row('brick',x+8,x+12,3); block(9,3); block(11,3);
          block(10,7,'1up'); coins(13,3,2); break;
        case 'P':
          pipe(2,2); pipe(9,region<2?2:3); pipe(15,region<2?3:4);
          arch(4,4,3); if (region) mob(7,'koopa'); if (region>=3) mob(13); break;
        case 'B':
          mob(4,'koopa'); mob(10); if (region) mob(13); coins(6,3,1);
          b.row('brick',x+9,x+13,4); block(11,4,region>2?'star':'power'); break;
        case 'G':
          hole(6,gap); arch(5,gap+2,2); b.stairs(x+10,3,1); coins(11,3,4); break;
        case 'A':
          stack(3,2,1); stack(6,2,2); b.row('hard',x+9,x+12,4); arch(8,7,5);
          mob(12,'fly',2,2); break;
        case 'T':
          pipe(3,2); b.row('brick',x+7,x+10,4); block(8,4,'power'); pipe(13,3);
          mob(11,npc); coins(6,5,6); break;
        case 'S':
          b.stairs(x+3,5,1); hole(8,gap); b.stairs(x+8+gap,5,-1);
          arch(7,gap+2,6); if (region>=2) mob(18,'koopa'); break;
        case 'C':
          hole(5,8); pad(7,0.6,4,'slide',1.35,1.05+region*0.09);
          coins(7,4,2); if(region>=4) mob(15); break;
        case 'F':
          hole(4,13); pad(5,1,3,'fall'); pad(10,2,2,'fall'); pad(14,1,2,'fall');
          arch(7,7,2); hint(x,'橙色踏板会掉落 · 持续向前跳'); break;
        case 'M':
          pad(4,0.42,2,'spring'); stack(9,3,5); coins(9,3,6); arch(5,5,6);
          b.stairs(x+12,3,-1); hint(x,'青色弹板自动弹起 · 在空中控制方向'); break;
        case 'D':
          hole(4,14); pad(5,1.7,3,'lift',1.25,1.4); pad(10,2.2,3,'lift',1.25,-1.55);
          pad(15,1,2,'slide',0.8,1.7); coins(8,6,4); break;
        case 'J':
          stack(3,2,2); hole(5,12); pad(7,2,2,'fall'); pad(12,2.6,3,'slide',1.1,1.6);
          arch(10,6,4); mob(19,'fly',1.5,2); break;
        case 'K':
          stack(3,2,1); hole(5,4); stack(9,3,1); hole(12,gap); arch(4,6,3);
          arch(11,gap+2,2); hint(x,'按住奔跑起跳 · 越过长缺口'); break;
        case 'H':
          mob(5,'hopper'); stack(9,2,2); block(10,5,'power'); mob(14,'hopper');
          arch(6,5,3); break;
        case 'V':
          hazard(5); stack(8,2,2); hazard(13); coins(7,4,4);
          hint(x,'地面闪光后会喷火 · 看准间隔'); break;
        case 'L':
          hole(4,12); pad(5,1,3,'lift',0.8,1.8); stack(10,2,3,-1); hazard(11);
          pad(14,1,2,'fall'); coins(9,4,4); break;
        case 'U': case 'u': {
          const h = sea ? 2 : 3;
          pipe(5,h); coins(5,2,h+2); b.room = room;
          b.portals.push({x:x+6,y:G+h,to:room+3,kind:'in'});
          b.stairs(x+10,3,-1); if(!sea) mob(14);
          hint(x+2,'站上金环水管 · 按 ↓ 进入密室'); break;
        }
        // Coral gates leave at least four units of vertical clearance.
        case 'a':
          stack(6,3,3); arch(4,7,4); mob(12,'ray',2,2); break;
        case 'b':
          stack(5,3,5,5); coins(4,6,2); stack(12,2,4); mob(14,'ray',6); break;
        case 'c':
          stack(4,2,5); stack(11,2,5,5); coins(3,4,7); coins(10,4,2);
          mob(9,'jelly',3.6,1.8); break;
        case 'd':
          mob(5,'ray',2.5,3); mob(11,'ray',6,3); arch(6,6,2); block(14,4,'power'); break;
        case 'e':
          stack(4,2,3); stack(4,2,3,7); stack(12,2,4);
          coins(3,5,5); mob(10,'jelly',4,2.6); coins(12,3,7); break;
        case 'f':
          stack(4,3,6,4); stack(10,3,6); mob(9,'ray',4,1.5); coins(4,4,1); coins(10,5,7); break;
        case 'g':
          mob(4,'jelly',4.5,3); mob(9,'jelly',3,2); mob(14,'jelly',5.4,2.5); coins(6,6,7); break;
        case 'h':
          stack(5,3,3); stack(5,3,3,7); mob(10,'ray',4,2.5);
          stack(13,2,4,6); stack(13,2,2); coins(4,4,5); coins(12,4,3); break;
        default: throw Error('Unknown route: '+ch);
      }
      x += span(ch);
    }
    if (b.room) {
      b.ground(room,room+28); b.ceil(room,room+28,10);
      if (index%3===0){
        b.stairs(room+5,4,1); b.coinArc(room+6,8,5);
        b.row('brick',room+11,room+15,3); b.q(room+13,3,'1up'); b.coinRow(room+10,room+18,1);
      } else if(index%3===1) {
        b.row('hard',room+5,room+8,2); b.row('hard',room+13,room+16,2);
        b.coinArc(room+6,10,4); b.coinRow(room+4,room+17,1);
        b.q(room+10,4,'1up'); b.q(room+11,4,'power');
      } else {
        b.coinArc(room+3,6,2); b.coinArc(room+12,6,2);
        b.stairs(room+7,4,1); b.stairs(room+11,4,-1);
        b.q(room+10,7,'1up'); b.coinRow(room+8,room+13,5);
      }
      b.pipe(room+19,2);
      const entrance = b.portals[0];
      b.portals.push({x:room+20,y:G+2,to:entrance.x+3,kind:'out'});
      // An optional second exit at the far end of selected vaults.
      if ([2,9,18,24].includes(index)) {
        b.pipe(room+25,3);
        b.portals.push({x:room+26,y:G+3,to:index+2,kind:'skip'});
      }
    }
    if (keep) {
      checkpoint(2); block(4,3,'power');
      b.arena = {left:x+7, right:goal-2, hp:2+Math.floor(region/2), rank:region};
      hint(x+3,'跳踩发光核心 · 留意冲刺预警');
    } else if (!sea) {
      b.stairs(end+1,5,1); b.coinArc(end+4,5,6);
    }
    b.flag(goal); b.castle(goal+5);
    return b;
  }
  SM.levels = routes.map((_,i) => () => course(i));
})();
