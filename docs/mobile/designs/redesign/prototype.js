(() => {
  'use strict';
  const D = FIXTURE;
  const $ = (selector, root = document) => root.querySelector(selector);
  const $$ = (selector, root = document) => [...root.querySelectorAll(selector)];
  const view = $('#view'), scroller = $('#scroller'), dialog = $('#layer');
  const lightPreference = matchMedia('(prefers-color-scheme: light)');
  const wide = matchMedia('(min-width: 960px)');
  const state = {
    route: {page:'overview'}, theme:'dark', connection:'online', source:'desk', paired:['desk','backup'], time:D.sources.desk.time,
    metric:'token', trendDay:25, calendarDay:25, modelDay:25, range:0, rankMetric:'token', detailMetric:'token', group:'agent', modelSelected:0,
    widgetStyle:'color', widgetDevice:'all', widgetAccount:'c5', quota:'normal', pairMode:'success', pairStep:'invite', entry:'', entryError:'', coverage:'full',
    modal:null, task:0, refreshing:false, operation:'', notice:''
  };
  const stack = [];
  const tabs = [['overview','总览','overview'],['devices','设备','devices'],['quotas','额度','quotas'],['settings','设置','settings']];
  const pageNames = {...Object.fromEntries(tabs.map(([k,n])=>[k,n])),report:'周报', models:'模型排行', device:'设备详情', model:'模型详情', widgets:'小组件预览', pair:'添加设备',routes:'连接路径','route-form':'路径地址','route-order':'编辑路径'};
  const el = document.documentElement;
  const esc = (s) => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
  const extraIcons = {
    refresh:'M20 7v5h-5M4 17v-5h5M5.2 8a8 8 0 0 1 12.6-2L20 9M4 15l2.2 3A8 8 0 0 0 19 16', plus:'M12 5v14M5 12h14',
    calendar:'M4 5h16v15H4zM4 10h16m-11-7v4m6-4v4', activity:'M2 12h5l3-7 4 14 3-7h5', share:'M8 8H5v13h14V8h-3m-4 7V3m-4 4 4-4 4 4',
    link:'m9 13 5-5m-5 8-2 2a3.5 3.5 0 0 1-5-5l4-4a3.5 3.5 0 0 1 5 0m2-1 2-2a3.5 3.5 0 0 1 5 5l-4 4a3.5 3.5 0 0 1-5 0',
    alert:'m12 3 10 17H2zM12 9v4m0 3v.1', camera:'M4 7h4l2-3h4l2 3h4v13H4zM15 13a3 3 0 1 1-6 0 3 3 0 1 1 6 0Z',
    image:'M3 4h18v16H3zM3 17l5-5 4 3 4-5 5 6m-12-8v.1', keyboard:'M2 6h20v12H2zM6 10h.1M10 10h.1M14 10h.1M18 10h.1M8 14h8',
    phone:'M7 2h10v20H7zM11 18h2', terminal:'m4 6 6 6-6 6m9 0h7', menu:'M5 12h.1m6.9 0h.1m6.9 0h.1', arrow:'M4 12h16m-6-6 6 6-6 6',
    wifi:'M2 8a16 16 0 0 1 20 0M5 12a11 11 0 0 1 14 0m-11 4a6 6 0 0 1 8 0m-4 4h.1',
    network:'M9 3h6v5H9zM3 16h6v5H3zM15 16h6v5h-6zM12 8v4m-6 4v-4h12v4',
    globe:'M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Zm0 0a4 9 0 0 1 0 18 4 9 0 0 1 0-18ZM3 12h18',
    relay:'M12 12v8m-3 0h6M7 5a7 7 0 0 0 0 10m10-10a7 7 0 0 1 0 10M10 8a3 3 0 0 0 0 4m4-4a3 3 0 0 1 0 4m-2-2h.1',
    shield:'M12 3 4 6v6c0 4 3 7 8 9 5-2 8-5 8-9V6l-8-3Zm-4 9 3 3 5-6',
    bolt:'M13 2 5 14h6l-1 8 9-12h-6l1-8Z', branch:'M6 4v16m0-4h7a4 4 0 0 0 4-4V7m-3 2 3-3 3 3',
    order:'M9 6h11M9 12h11M9 18h11M4 5h1v4m-1 3h2l-2 4h2', up:'m5 15 7-7 7 7', down:'m5 9 7 7 7-7',
  };
  const ico = name => `<svg class="icon" aria-hidden="true" viewBox="0 0 24 24">${extraIcons[name]?`<path d="${extraIcons[name]}"/>`:`<use href="#icon-${name}"/>`}</svg>`;
  const attr = (a,k='') => `data-a="${esc(a)}" data-k="${esc(k)}"`;
  const btn = (a,k,label,cls='button',icon='',more='') => `<button type="button" class="${cls}" ${attr(a,k)} ${more}>${icon?ico(icon):''}${esc(label)}</button>`;
  const actionHTML = (a,k,body,cls,more='') => `<button type="button" class="${cls}" ${attr(a,k)} ${more}>${body}</button>`;
  const tool = (a,k,label,i) => actionHTML(a,k,ico(i),'tool',`aria-label="${esc(label)}" title="${esc(label)}"`);
  const link = (a,k,label) => actionHTML(a,k,`${esc(label)}${ico('chevron')}`,'link');
  const badge = (s,tone='neutral',icon='') => `<span class="badge ${tone}">${icon?ico(icon):''}${esc(s)}</span>`;
  const separator = '<div class="separator" aria-hidden="true"></div>';
  const text = (s, cls='meta') => `<p class="${cls}">${esc(s)}</p>`;
  const meta = (s,i='clock') => `<p class="meta-row meta">${ico(i)}<span>${esc(s)}</span></p>`;
  const head = (s, desc='', date='') => `<header class="title-block"><div class="heading"><h1 tabindex="-1">${esc(s)}</h1>${date?`<span class="meta">${esc(date)}</span>`:''}</div>${desc?text(desc):''}</header>`;
  const heading = (s,tail='') => `<div class="section-head"><h2>${esc(s)}</h2>${tail}</div>`;
  const brand = '<span class="brand"><img src="tokenmeter.svg" alt="">TokenMeter</span>';
  const metrics = (a,b,first='Token',second='估算费用') => `<div class="metrics">${metric(first,token(a),'token')}${metric(second,fee(b),'cost',b==null)}</div>`;
  const metric = (k,v,c='',unknown=false) => {
    const reading = c==='token'&&v.endsWith(' Token')?`<span class="value-with-unit">${esc(v.slice(0,-6))} <small>Token</small></span>`:esc(v);
    return `<div class="metric"><span class="meta">${esc(k)}</span><strong class="num ${c}${unknown?' unknown':''}">${reading}</strong></div>`;
  };
  const row = (a,k,name,value='',i='') => actionHTML(a,k,`<span class="row">${i?ico(i):''}<b>${esc(name)}</b></span>${value?`<span class="meta">${esc(value)}</span>`:''}${ico('chevron')}`,'setting');
  const seg = (name,a,opts,val) => `<div class="seg" role="group" aria-label="${esc(name)}">${opts.map(([k,n])=>btn(a,k,n,'', '', `aria-pressed="${val===k}"`)).join('')}</div>`;
  const notice = (s,body,style='neutral',i='alert',footer='') => `<section class="notice ${style}" ${style==='error'?'role="alert"':'role="status"'}><b class="row">${ico(i)}${esc(s)}</b>${text(body,'')}${footer}</section>`;
  const digits = Number.prototype.toFixed;
  const f2 = n => digits.call(n+1e-9,2);
  const token = n => n==null?'Token 未知':n===0?'0 Token':n>=1000?`${f2(n/1000)}B Token`:`${f2(n)}M Token`;
  const fee = n => n==null?'价格未知':`US$${f2(n)}`;
  const eq = n => n==null?'':`US$${Number(f2(n))} API 等值`;
  const noData = () => state.connection==='unpaired' || state.connection==='first' || state.connection==='noCache';
  const pathUnavailable = () => state.source && !paths.available(state.source);
  const stale = () => ['cached','failed'].includes(state.connection)||(!noData()&&pathUnavailable());
  const absolute = q => q.reset?`11月${q.reset[0]}日 ${q.reset[1]}（UTC+8）`:'重置时间未知';
  const source = () => D.sources[state.source]?.name || '未连接';
  const readText = () => `手机上次读取  ·  11月25日 ${state.time}`;
  const matrix = (day=25) => {
    const today = D.matrices[state.source]||D.matrices.desk;
    if(day===25) return state.connection==='zero'?today.map(line=>line.map(()=>[0,0])):today;
    if(day===24) return D.matrices.priorDay;
    const vals = reading(day);
    return today.map(device=>device.map(([t,c])=>[(vals?.[0]==null?null:vals[0]*t/total(today.flat())[0]),(vals?.[1]==null?null:vals[1]*c/total(today.flat())[1])]));
  };
  const total = vals => [0,1].map(i=>vals.some(v=>v?.[i]==null)?null:Number(f2(vals.reduce((s,v)=>s+v[i],0))));
  const reading = day => day===25?(state.connection==='zero'?[0,0]:total((D.matrices[state.source]||D.matrices.desk).flat())):day>=19?D.recent[day-19]:day>=1?D.early[day-1]:D.october[day+4];
  const scopeDays = () => Array.from({length:[1,7,30][state.range]},(_,i)=>25-i).reverse();
  const scopeText = () => ['今天 · 11月25日','近 7 天 · 11月19日 – 25日','近 30 天 · 10月27日 – 11月25日'][state.range];
  const scopeMatrix = () => {
    const ms = scopeDays().filter(day=>reading(day)?.[0]!=null).map(matrix);
    if(state.range===0) return ms[0];
    return [0,1].map(i=>D.modelNames.map((__,j)=>total(ms.map(m=>m[i][j]))));
  };
  function toolbar(actions='', options={}) {
    const isSecondary=state.route.page!=='pair'&&(stack.length>0||!tabs.some(([k])=>k===state.route.page));
    const prev = stack.at(-1)?.route.page;
    const from = options.backName || pageNames[prev] || '总览';
    return `<header class="toolbar">${options.left|| (isSecondary?btn('back','',from,`back ${options.responsive?'responsive-focus':''}`,'chevron',`aria-label="返回${esc(from)}"`):brand)}<div class="tool-actions">${actions}</div></header>`;
  }
  const appearance = () => tool('theme-quick','','切换外观',el.dataset.theme==='light'?'moon':'sun');
  const refresh = () => tool('refresh','',state.refreshing?'正在刷新':'刷新','refresh');
  function connectPrompt(label='连接后查看今日用量') {
    return `<section class="card hero empty-card"><span class="bigmark">${ico('laptop')}</span><h2>${esc(label)}</h2>${text('连接一台运行 TokenMeter 的电脑，即可查看 Token、估算费用和套餐余量。','')}${separator}${meta('仅读取共享汇总 · 不包含原始对话','link')}${btn('pair','','前往连接','button primary wide','link')}</section>`;
  }
  function connectionNotice() {
    if (state.refreshing) return notice('正在刷新','保留上次数据，读取成功后原地更新。','accent','refresh');
    if (state.notice) return notice(state.notice,`${readText()}。`,'ok','check');
    const retry = btn('refresh','','重试','button wide','refresh');
    if(pathUnavailable()&&!noData()) return notice(`${source()} 的路径均不可达`,'仍显示同一设备的缓存。没有切换数据来源。','warn','alert',`<div class="actions">${retry}${btn('path-open',state.source,'查看连接路径')}</div>`);
    switch(state.connection){
      case 'cached': return notice(`${source()} 离线 · 显示缓存`,'账本日期、来源和上次成功读取时间保持不变。','warn','alert',retry);
      case 'noCache': return notice(`${source()} 离线`,'没有可用缓存。请让来源设备上线，或切换到可用来源。','warn','alert',`<div class="actions">${retry}${state.paired.length>1?btn('source-confirm',state.paired.find(x=>x!==state.source),'切换来源'):btn('pair','','添加设备')}</div>`);
      case 'failed': return notice('刷新失败','仍显示上次可用数据。检查来源设备在线后重试。','error','alert',retry);
      case 'first': return notice('设备已连接，正在首次读取','完成后会自动显示来源共享的账本。','ok','refresh');
      default: return '';
    }
  }
  function todayCard() {
    const [t,c] = reading(25);
    return `<section class="card hero" id="today" tabindex="-1" aria-label="今日用量"><div class="row between"><span class="row eyebrow">${ico('activity')}今日用量</span>${stale()?badge('缓存','warn','clock'):badge('已同步','ok','check')}</div>${metrics(t,c,'今日 Token')}${separator}<div class="source-row"><div class="row between"><span class="row small">${ico('laptop')}<b>${source()}</b></span><span class="meta">${D.devices.length} 台设备</span></div>${text(readText())}</div></section>`;
  }
  function bar(p,segments=20) {
    return `<div class="q-meter" style="--n:${segments}" aria-hidden="true">${Array.from({length:segments},(_,i)=>`<i${i<Math.round(p/100*segments)?' class="is-filled"':''}></i>`).join('')}</div>`;
  }
  const variant = q => {
    if(q.id!=='c5') return q;
    const variants={
      empty:{percent:0,tone:'error',label:'已用尽'}, wait:{reset:[25,'14:20'],read:'14:18',tone:'neutral',label:'等待更新'},
      price:{full:[80,null],reasons:[null,'缺少价格']}, token:{full:[null,40],reasons:['缺少 Token 记录',null]},
      samples:{label:'样本不足',tone:'neutral',full:[null,null],reasons:['样本不足','样本不足']},
      unavailable:{label:'来源未提供预估',tone:'neutral',full:[null,null],reasons:['来源未提供','来源未提供']}
    };
    return {...q,...variants[state.quota]};
  };
  const windows = () => D.windows.map(variant);
  const byId = id => windows().find(q=>q.id===id);
  const upcoming = () => windows().filter(q=>q.reset&&q.label!=='等待更新').sort((a,b)=>a.reset[0]-b.reset[0]||a.reset[1].localeCompare(b.reset[1])).slice(0,3);
  const estimateToken = n => n===0?'0 Token':n>=100?`${f2(n/100)} 亿 Token`:`${new Intl.NumberFormat('zh-CN',{maximumFractionDigits:2}).format(n*100)} 万 Token`;
  function quotaCard(q, flat=false) {
    const qname=`${q.provider} · ${q.window}`;
    const mark=`<span class="mark ${q.provider.toLowerCase()}">${ico(q.id.startsWith('c')&&q.provider==='Codex'?'terminal':q.provider==='AGY'?'models':'activity')}</span>`;
    const name=`${mark}<span><b>${qname}</b><small class="meta">${q.account}</small></span>`;
    const waiting=q.label==='等待更新';
    const compare=['当前余量预估','整窗 100% 预估'].map((n,i)=>{
      const w=i===1?1:q.percent/100;
      return `<div class="estimate"><dt>${n}</dt><dd><strong class="${q.full[0]==null?'meta':'num'}">${q.full[0]==null?q.reasons[0]:estimateToken(q.full[0]*w)}</strong><span class="amp" aria-hidden="true">/</span><strong class="${q.full[1]==null?'meta':'num cost'}">${q.full[1]==null?q.reasons[1]:eq(q.full[1]*w)}</strong></dd></div>`;
    }).join('');
    return `<section class="card q-card${flat?' flat':''}" data-tone="${q.tone}">${flat?`<div class="row q-title">${name}</div>`:actionHTML('window',q.id,name+ico('chevron'),'row q-title',`aria-label="查看 ${qname} · ${q.account}"`)}
      <div class="row between q-row"><span class="row"><strong class="num ${q.tone==='warn'?'warn':q.tone==='ok'?'token':''}">${q.percent}%</strong><span class="meta read-label">${waiting?'上次官方余量':'官方余量'}</span></span>${badge(q.label,q.tone,q.tone==='warn'?'alert':waiting?'clock':'')}</div>
      ${bar(q.percent)}<div class="q-times">${meta(q.reset?`重置  ·  ${absolute(q)}`:absolute(q))}${meta(`供应商读数  ·  11月25日 ${q.read}${stale()?' · 缓存':''}`)}</div>${separator}<dl class="estimates">${compare}</dl>${text((waiting?'仍以重置前的读数折算。':'')+'按已观察用量估算的 API 价值，非账单。','meta small')}
    </section>`;
  }
  function quotaSummary() {
    return `<section class="stack" id="quota-area">${heading('套餐额度',link('tab','quotas','全部额度'))}${quotaCard(byId('c5'))}${pending()}</section>`;
  }
  function pending() {
    const q=windows().find(q=>q.label==='等待更新');
    return q?actionHTML('window',q.id,`${ico('clock')}<span class="small">${q.provider} · ${q.window.replace(' · 5 小时','')}等待更新</span>${ico('chevron')}`,'pending row'):'';
  }
  function trend() {
    const cost=state.metric==='cost', max=cost?40:60;
    const select=reading(state.trendDay);
    const points=Array.from({length:7},(_,i)=>{
      const d=19+i, value=reading(d)[cost?1:0];
      return actionHTML('trend-day',d,`<b aria-hidden="true" style="--height:${Math.max(0,Math.min(100,value/max*100))}%"></b><span class="num">${d}</span>`,'bar',`aria-pressed="${d===state.trendDay}" aria-label="11月${d}日，${esc(cost?fee(value):token(value))}"`);
    }).join('');
    return `<section class="stack" id="trend" tabindex="-1">${heading('近七日趋势',link('page','report','周报'))}<div class="card trend" data-metric="${state.metric}"><div class="trend-controls"><div class="metric" aria-live="polite"><span class="meta">11月${state.trendDay}日${state.trendDay===25?' · 今天':''}</span><strong class="num">${cost?fee(select[1]):token(select[0])}</strong></div>${seg('趋势口径','metric',[['token','Token'],['cost','估算费用']],state.metric)}</div><div class="chart"><div class="axis num" aria-hidden="true"><span>${max}${cost?'':'M'}</span><span>${max/2}${cost?'':'M'}</span><span>0</span></div><div class="plot" role="group" aria-label="11月19日到25日 · ${cost?'美元估算费用':'Token 用量'}">${points}</div></div>${text(cost?'单位：美元（USD）':'单位：百万 Token','meta small')}</div></section>`;
  }
  const tintedRamp=['#0c2c3c','#37768e','#5b9db3','#77b9c9','#93c9d5','#abd9e2','#cceaf1'];
  function heatCell(value, tint=false) {
    if(value==null) return '';
    const level=HEATMAP.findLastIndex(b=>b.minimumTokens<=Math.round(value*1e6));
    const mode=el.dataset.theme;
    const fg=level===0?'var(--muted)':tint?(level===1?'#fff':'#001522'):level===1?(mode==='dark'?'#fff':'#001522'):mode==='light'?'#fff':'#001522';
    return `style="--heat:${tint?tintedRamp[level]:HEATMAP[level][mode]};--heat-ink:${fg}"`;
  }
  function calendarCells(widget=false) {
    const dayCells=Array.from({length:42},(_,i)=>{
      const day=i-5;
      if(day<1||day>30) return '<span aria-hidden="true"></span>';
      const r=day<=25?reading(day):null, value=r?.[0];
      const key=day>25?'future':!r?'unread':value==null?'unknown':value===0?'zero':'';
      const mini=key==='unknown'?'<em aria-hidden="true">?</em>':key==='zero'&&day!==25?'<em aria-hidden="true">—</em>':'';
      const dot=day===25?'<i aria-hidden="true"></i>':'';
      const tint=widget&&state.widgetStyle==='tinted', opts=heatCell(value,tint);
      const stamp=key==='unread'?'未读取':key==='unknown'?'Token 未知':key==='zero'?'已知零用量':token(value);
      const label=`11月${day}日${day===25?'，今天':''}，${stamp}${r?', '+fee(r[1]):''}`;
      const inner=`<span class="num">${day}</span>${dot||mini}`;
      return day>25||widget?`<span class="bystander ${key}" ${opts}>${inner}</span>`:actionHTML('calendar-day',day,inner,`day ${key}`,`${opts} aria-pressed="${state.calendarDay===day}" aria-label="${label}"`);
    });
    return `<div class="calendar-grid" ${widget?'aria-hidden="true"':'role="group" aria-label="11月用量日历，周一开列"'}>${['一','二','三','四','五','六','日'].map(x=>`<span class="small muted" aria-hidden="true">${x}</span>`).join('')}${dayCells.join('')}</div>`;
  }
  function calendar() {
    const d=state.calendarDay, r=reading(d);
    return `<section class="stack" id="month" tabindex="-1">${heading('用量日历','<span class="meta">2026 年 11 月</span>')}<div class="card calendar">${calendarCells()}
      <label class="calendar-alt meta">选择日期<select id="calendar-select">${Array.from({length:25},(_,i)=>`<option value="${i+1}" ${d===i+1?'selected':''}>11月${i+1}日</option>`).join('')}</select></label>
      ${text('— 零用量 · 虚线未读 · ? 未知 · 仅日号为未来日期','meta small')}${separator}
      <div class="row between day-read" aria-live="polite"><b class="small">11月${d}日${d===25?' · 今天':''}</b><span>${r?`<strong class="num token">${token(r[0])}</strong><strong class="num cost">${fee(r[1])}</strong>`:'<span class="meta">未读取</span>'}</span></div>
      </div></section>`;
  }
  const deviceRows = m => D.devices.map((name,id)=>({id,name,vals:total(m[id]),icon:id?'laptop':'devices'}));
  const modelRows = m => D.modelNames.map((name,id)=>({id,name,vals:total(m.map(device=>device[id])),icon:'models'}));
  const shortToken = v => token(v).replace(/ (?:Token)$/,'');
  function ranked(rows, action='', basis='token', gauge=false, label='') {
    const i=basis==='cost'?1:0;
    const denom=rows.reduce((s,x)=>s+(x.vals[i]??0),0);
    return `<div class="card rank-list">${[...rows].sort((a,b)=>(b.vals[i]??-1)-(a.vals[i]??-1)).map((r,j)=>{
      const pct=denom&&r.vals[i]!=null?r.vals[i]/denom*100:null;
      const chosen=action==='model'&&state.route.page==='models'&&state.modelSelected===r.id;
      const subtitle=[pct!=null?`${pct.toFixed(1)}%`:'占比未知',label].filter(Boolean).join(' · ');
      const lead=`<span class="rank-leading"><span class="ranknum num">${r.icon==='laptop'||r.icon==='devices'?ico(r.icon):String(j+1).padStart(2,'0')}</span><span><b class="rank-name">${r.name}</b><small class="meta">${subtitle}</small></span></span>`;
      const vals=`<span class="rankvalues num">${i===1?`<span class="cost">${fee(r.vals[1])}</span><small class="token">${shortToken(r.vals[0])}</small>`:`<span class="token">${shortToken(r.vals[0])}</span><small class="cost">${fee(r.vals[1])}</small>`}</span>`;
      return `<div class="rank-item"${chosen?' data-chosen':''}>${action?actionHTML(action,r.id,lead+vals+ico('chevron'),'list-row',chosen?'aria-current="true"':''):`<div class="list-row">${lead}${vals}</div>`}${gauge&&pct!=null?bar(pct):''}</div>`;
    }).join('')}</div>`;
  }
  function overview() {
    const top=toolbar(refresh()+appearance())+head('总览','','11月25日 · 周三')+connectionNotice();
    if(state.connection==='unpaired') return top+connectPrompt();
    if(state.connection==='first') return top+`<section class="card hero" aria-busy="true"><div class="metrics">${['今日 Token','估算费用'].map(n=>`<div class="metric"><span class="meta">${n}</span><div class="skeleton" aria-hidden="true"></div></div>`).join('')}</div>${meta('已连接，等待账本读数','refresh')}</section>`;
    if(noData()) return top;
    const scope=matrix();
    return top+todayCard()+(state.connection==='zero'?notice('今日已知零用量','来源确认今天尚未记录用量。','neutral','check'):'')+`<div class="overview-grid">${quotaSummary()}${trend()}${calendar()}
      <section class="stack" id="summary">${heading('设备用量',link('tab','devices','全部设备'))}${ranked(deviceRows(scope),'device')}${heading('常用模型',link('page','models','模型排行'))}${ranked(modelRows(scope).slice(0,2),'model')}</section></div>`;
  }
  function resetRows() {
    return `<section class="card reset-list">${heading('最近三次重置')}${meta('本地时间 · UTC+8')}${upcoming().map(q=>actionHTML('window',q.id,`<span><b>${q.provider} · ${q.window}</b><small class="meta">${q.account}</small></span><time class="meta num nowrap" datetime="2026-11-${q.reset[0]}T${q.reset[1]}:00+08:00">11/${q.reset[0]} ${q.reset[1]}</time>${ico('chevron')}`,'list-row')).join('')}</section>`;
  }
  function quotas() {
    const top=toolbar(refresh()+appearance())+head('额度','查看官方剩余与下一次重置')+connectionNotice();
    if(noData()) return top+(state.connection==='unpaired'?connectPrompt('连接后查看账户额度'):'');
    const all=windows(), tight=all.filter(q=>q.label!=='等待更新').reduce((a,b)=>a.percent<=b.percent?a:b), first=upcoming()[0];
    const priority=`<section class="card hero priority"><div class="row between">${actionHTML('window',tight.id,`<span class="stack"><span class="meta warn">最紧张的窗口</span><strong>${tight.provider} · ${tight.window}</strong><small class="meta">${tight.account}</small></span><span class="stack"><b class="num warn">${tight.percent}%</b>${badge(tight.label,tight.tone)}</span>`,'row q-title between')}</div>${bar(tight.percent)}${first?actionHTML('window',first.id,`${ico('clock')}<span class="small">下一次重置 · ${absolute(first)}</span>${ico('chevron')}`,'pending row'):''}</section>`;
    const list=['Codex','Claude','AGY'].map(name=>`<section class="accounts"><h3>${name} <span class="meta">· ${all.find(q=>q.provider===name).account}</span></h3>${all.filter(q=>q.provider===name).map(q=>quotaCard(q)).join('')}${name==='Codex'?`<div class="card"><div class="row between"><b>Codex 积分</b><strong class="num cost">123.46 Credits</strong></div>${text('没有套餐用尽后可归属的扣减样本；不展示折算。')}</div>`:''}</section>`).join('');
    return top+`<div class="split-2"><div class="stack">${priority}${pending()}${resetRows()}</div><div class="stack" id="account-list" tabindex="-1">${heading('账户与额度池')}${list}</div></div>`;
  }
  function connectionRows() {
    return `<section class="stack" id="connections" tabindex="-1">${heading('我的连接',link('pair','','添加设备'))}<div class="card settings-card">${state.paired.length?state.paired.map(k=>{
      const x=D.sources[k], active=k===state.source, offline=!paths.available(k)||active&&(stale()||state.connection==='noCache');
      const stateLabel=offline?'离线':active?'当前来源':'备用';
      const last=active?state.time:x.time;
      return actionHTML('path-open',k,`<span class="mark normal">${ico('laptop')}</span><span class="source-name"><strong>${x.name}</strong><span class="meta">${paths.describe(k)}</span>${last?`<span class="meta small">上次读取 · 11月25日 ${last}</span>`:''}</span>${badge(stateLabel,offline?'warn':active?'ok':'neutral',active&&!offline?'check':'')}${ico('chevron')}`,'source-overview row',state.route.page==='routes'&&state.route.id===k?'aria-current="true"':'');
    }).join(''):text('暂无连接，请先添加设备。','meta v-pad')}</div>${text('同一设备换路径不换账本。切换来源是改用另一台设备。','meta source-note')}</section>`;
  }
  function devicesPage() {
    const top=toolbar(tool('pair','','添加设备','plus')+refresh())+head('设备','按当前来源追查设备用量')+connectionNotice();
    if(noData()) return top+(state.connection==='unpaired'?connectPrompt('连接后查看设备用量'):'')+connectionRows();
    const scope=scopeMatrix(), values=total(scopeDays().filter(d=>reading(d)).map(reading));
    const cards=`<div class="stack">${seg('统计区间','range',[[0,'今天'],[1,'近 7 天'],[2,'近 30 天']],state.range)}<div class="card hero">${text(`${scopeText()} · 2 台设备`)}${metrics(...values,'Token 合计')}${separator}${meta(`${source()} · ${readText()}`,'laptop')}</div>${heading('设备排行')}${seg('设备排行口径','rank-metric',[['token','Token'],['cost','估算费用']],state.rankMetric)}${ranked(deviceRows(scope),'device',state.rankMetric,true,stale()?'缓存':'已同步')}</div>`;
    return top+`<div class="split-2">${cards}${connectionRows()}</div>`;
  }
  function activityGroups(id) {
    if(state.connection==='zero'&&state.range===0) return [];
    const src=id===0?D.projects:D.projects.slice(0,2).map(p=>({...p,ids:p.ids.map(a=>a+30)}));
    const combined = new Map();
    for(const project of src){const k=state.group==='agent'?project.agent:project.name; if(!combined.has(k)) combined.set(k,new Set());for(const i of project.ids) combined.get(k).add(i);}
    return [...combined].sort((a,b)=>b[1].size-a[1].size);
  }
  function deviceDetail() {
    const id=Number(state.route.id)||0, basic=toolbar(refresh())+head(D.devices[id],`设备详情 · ${scopeText()}`)+connectionNotice();
    if(noData()) return basic;
    const usage=scopeMatrix()[id], unavailable=state.coverage==='details', zero=state.connection==='zero'&&state.range===0;
    const src=zero?[]:D.projects.slice(0,id===0?5:2), uniqueIDs=new Set(src.flatMap(p=>p.ids)), agents=new Set(src.map(p=>p.agent));
    const counts=[['项目',unavailable?'—':src.length],['Agent',agents.size],['去重对话',unavailable?'—':uniqueIDs.size]];
    const stats=`<dl class="detail-stats">${counts.map(([n,v])=>`<div><dt class="meta">${n}</dt><dd class="num">${v}</dd></div>`).join('')}</dl>`;
    const models=D.modelNames.map((name,id)=>({id,name,vals:usage[id]}));
    const activity=unavailable?text('暂无统计'):zero?text('已知零对话'):`<div class="card settings-card">${activityGroups(id).map(([k,v])=>`<div class="setting"><span>${esc(k)}</span><b class="num">${v.size} 个</b></div>`).join('')}</div>`;
    return basic+`<section class="card hero">${metrics(...total(usage))}${separator}${stats}${meta(`${source()} · ${readText()}`)}${text(unavailable?'来源未提供项目和对话明细。':state.range?'项目和对话仅覆盖所选区间内的 11月25日。':'跨模型的同一对话只计一次。')}</section>${heading('模型用量')}${seg('设备模型排序','detail-metric',[['token','Token'],['cost','估算费用']],state.detailMetric)}${zero?notice('已知零用量','所选区间没有记录 Token 或费用。','neutral','check'):ranked(models,'',state.detailMetric,true)}${heading('对话分布')}${seg('对话分组','group',[['agent','按 Agent'],['project','按项目']],state.group)}${activity}${text('组内去重；同一对话可能跨组，不把各组相加。')}`;
  }
  function modelCard(id,day) {
    const all=matrix(day), r=modelRows(all)[id], daily=reading(day);
    const pct=daily?.[0]>0&&r.vals[0]!=null?r.vals[0]/daily[0]*100:null;
    const parts=D.devices.map((name,d)=>({name,id:d,vals:all[d][id],icon:d?'laptop':'devices'}));
    return `<section class="stack" id="model-detail" tabindex="-1"><div class="section-head models-companion"><h2>${r.name}</h2></div><div class="card hero">${metrics(...r.vals)}${separator}${text(pct!=null?`占全部 Token · ${pct.toFixed(1)}%`:'当日占比未知')}${pct!=null?bar(pct):''}</div>${heading('分设备用量')}${ranked(parts,'device','token',true)}${r.vals[1]==null?notice('价格未知','来源未提供该模型的计价，Token 仍计入当日汇总。'):''}</section>`;
  }
  function modelsPage() {
    const top=toolbar()+head('模型排行','按记账日期比较模型用量')+connectionNotice();
    if(noData()) return top+(state.connection==='unpaired'?connectPrompt('连接后查看模型排行'):'');
    const dd=`<div class="card settings-card">${row('model-date','','记账日期',`11月${state.modelDay}日${state.modelDay===25?' · 今天':''}`,'calendar')}</div>`;
    const r=reading(state.modelDay);
    const content=!r||r[0]==null?notice(r?'Token 未知':'尚未读取','没有可用的 Token 数据用于排序。'):ranked(modelRows(matrix(state.modelDay)), 'model','token',true);
    return top+`<div class="split-2"><div class="stack">${dd}${meta(`${source()} · ${readText()}`,'laptop')}${heading('按当日 Token 排行')}${content}</div><div class="models-companion">${r?.[0]!=null?modelCard(state.modelSelected,state.modelDay):''}</div></div>`;
  }
  function modelDetail() {
    const id=Number(state.route.id)||0, day=state.route.day||state.modelDay;
    return toolbar()+head(D.modelNames[id],`模型详情 · 11月${day}日 · ${source()}`)+connectionNotice()+(noData()?'':modelCard(id,day));
  }
  const reportEntries = () => [23,24,25].map(d=>({d,t:reading(d)[0],c:state.coverage==='cost'&&d===24?null:reading(d)[1]}));
  const reportCopy = () => `TokenMeter · 本周至今（11月23日 – 11月25日）\n${reportEntries().map(({d,t,c})=>`11/${d}  ${token(t)}  ·  ${fee(c)}`).join('\n')}\n11月25日尚未结束。`;
  function report() {
    const basic=toolbar(tool('share','','分享周报','share'))+head('周报',`本周至今 · ${source()}`)+connectionNotice();
    if(noData()) return basic;
    const entries=reportEntries(), amounts=[entries.reduce((a,b)=>a+b.t,0),entries.reduce((a,b)=>a+(b.c??0),0)];
    const previous=total(D.priorWeek), hasAll=entries.every(x=>x.c!=null);
    const change=(a,b)=>`${a>=b?'+':''}${((a/b-1)*100).toFixed(1)}%`;
    const compare=([name,fn,css],i)=>`${separator}<div class="compare"><div><p class="meta">${name}</p><div class="read-values"><b class="num ${css}">${fn(amounts[i])}</b><span class="meta">对 ${fn(previous[i])}</span></div></div>${!i||hasAll?badge(change(amounts[i],previous[i]),i?'purple':'accent'):badge('覆盖 2 / 3 天')}</div>`;
    const adjusted=D.matrices.weekToDate.map((line,i)=>line.map(([t,c],j)=>[t-D.matrices.desk[i][j][0]+matrix()[i][j][0],hasAll?c-D.matrices.desk[i][j][1]+matrix()[i][j][1]:null]));
    return basic+`<section class="card hero weekly"><div class="row between"><div>${text('本周至今')}<b class="num">11/23 – 11/25</b></div><div class="before">${text('上周同期')}<span class="num meta">11/16 – 11/18</span></div></div>${[['Token',token,'token'],['估算费用',fee,'cost']].map(compare).join('')}</section>
    ${text((hasAll?'':'费用仅覆盖本周 2 / 3 天，不比较费用变化。')+'包括尚未结束的 11月25日。')}${heading('主要设备')}${ranked(deviceRows(adjusted))}${heading('主要模型')}${ranked(modelRows(adjusted))}${btn('share','','分享周报','button wide','share')}`;
  }
  function settingsPage() {
    const themeName={system:'跟随系统',dark:'深色',light:'浅色'}[state.theme];
    return toolbar()+head('设置')+`<section class="stack">${heading('外观')}<div class="card settings-card">${row('theme-menu','','主题',themeName,'sun')}</div></section><section class="stack">${heading('数据连接')}<div class="card settings-card">${row('connections','','当前来源',source(),'laptop')}${row('connections','','上次读取',state.source?`11月25日 ${state.time}${stale()?' · 缓存':''}`:'未读取','clock')}${row('connections','','管理连接','','link')}${row('pair','','添加设备','','plus')}</div></section><section class="stack">${heading('小组件')}<div class="card settings-card">${row('page','widgets','小组件预览','','overview')}</div></section>${text('仅读取来源共享的用量汇总；不会上传原始对话。')}`;
  }
  const widgetHeading = (t,i) => `<span class="row between"><b class="row small">${ico(i)}${t}</b>${stale()?badge('缓存','warn'):''}</span>`;
  const widgetLine = (a,b,c) => `<span class="widget-line small"><span>${a}</span><span class="num token">${b}</span><span class="num cost">${c}</span></span>`;
  function widgetsPage() {
    const style=state.widgetStyle;
    const controls=seg('预览外观','widget-style',[['color','全彩'],['tinted','系统着色'],['lock','锁屏']],style);
    const device=state.widgetDevice==='all'?'全部设备 · 2 台':D.devices[Number(state.widgetDevice)];
    const no=noData(), nr=upcoming()[0], aq=byId(state.widgetAccount);
    const v=state.widgetDevice==='all'?reading(25):total(matrix()[Number(state.widgetDevice)]);
    const str=`11/25 ${state.time}${stale()?' · 缓存':' · 读取'}`;
    const noBody=`${text(state.connection==='unpaired'?'连接设备后查看用量与额度。':'等待来源提供可用读数。')}${text(state.connection==='unpaired'?'前往连接 ›':'查看连接 ›','meta token')}`;
    const usageHead=widgetHeading('今日用量','activity');
    const usageTiny=`${usageHead}<b class="num token">${token(v[0])}</b><b class="num cost">${fee(v[1])}</b><span class="meta small">${device}<br>${str}</span>`;
    const usageLarge=`${usageHead}${metrics(...v)}${separator}<span class="meta small">${device} · ${str}</span>`;
    const reset=widgetHeading('下一次重置','clock')+`<b>${nr.provider} · ${nr.window}</b><span class="meta">${nr.account}</span><b class="num warn">${nr.reset[1]}</b><span class="meta">11月${nr.reset[0]}日 · UTC+8${stale()?` · 缓存 ${nr.read}`:''}</span>`;
    const topDays=Array.from({length:7},(_,i)=>({d:19+i,v:reading(19+i)})).sort((a,b)=>b.v[0]-a.v[0]).slice(0,3);
    const top=widgetHeading('七日消耗 Top 3','overview')+topDays.map(({d,v},i)=>`${i?separator:''}${widgetLine(`${i+1} · 11/${d}`,shortToken(v[0]),fee(v[1]))}`).join('')+`<span class="meta small">${str}</span>`;
    const accountSmall=widgetHeading('账户额度','quotas')+`<b>${aq.provider} · ${aq.window}</b><span class="meta">${aq.account}</span><b class="num warn">${aq.percent}%</b>${bar(aq.percent,10)}<span class="meta">${aq.label==='等待更新'?'等待更新':absolute(aq)}${stale()?` · 缓存 ${aq.read}`:''}</span>`;
    const accountMid=widgetHeading('账户额度','quotas')+['Codex','Claude','AGY'].map((name,i)=>{
      const q=windows().filter(w=>w.provider===name).reduce((a,b)=>a.percent<=b.percent?a:b);
      return `${i?separator:''}${widgetLine(`${q.provider} · ${q.window}`,`${q.percent}%`,q.label==='等待更新'?'等待更新':q.reset?`11/${q.reset[0]} ${q.reset[1]}`:'重置未知')}`;
    }).join('')+`<span class="meta small">${stale()?'缓存 · ':''}供应商读数 11/25 14:18–14:28</span>`;
    const heat=widgetHeading('用量热力图','calendar')+text('2026 年 11 月 · 标记 25 日为今天')+calendarCells(true)+`<span class="meta small">${str}</span>`;
    const make = (id,n,size,to,body,cls='') => `<figure class="widget-figure">${actionHTML('widget',id,no?widgetHeading(n,'link')+noBody:body,`widget ${cls}`,`aria-label="${n}，${size}，${no?'查看连接':to}${stale()?`，缓存，11月25日 ${state.time} 读取`:''}"`)}<figcaption class="meta">${n} · ${size} → ${no?'连接入口':to}</figcaption></figure>`;
    const settings=`<div class="widget-controls meta"><label>设备<select id="widget-device"><option value="all">全部设备</option>${D.devices.map((n,i)=>`<option value="${i}" ${state.widgetDevice===String(i)?'selected':''}>${n}</option>`).join('')}</select></label><label>账户<select id="widget-account">${['c5','cla','agyg'].map(id=>`<option value="${id}" ${state.widgetAccount===id?'selected':''}>${byId(id).provider} · ${byId(id).account}</option>`).join('')}</select></label></div>`;
    let grid;
    if(style==='lock'){
      const q=aq, label=no?'尚未配对，打开连接入口':`${q.provider} ${q.account} ${q.window}，官方余量 ${q.percent}%，${absolute(q)}${stale()?`；缓存，11月25日 ${q.read} 读取。`:''}`;
      const circle=`<b class="num">${no?'—':q.percent+'%'}</b>${stale()?'<small class="meta">缓存</small>':''}`;
      const rect=no?'<b>前往连接</b>':`<b class="small">${q.provider} · ${q.account} · ${q.window}</b><b class="num">${q.percent}%</b><span class="meta">${absolute(q)}${stale()?` · 缓存 ${q.read}`:''}</span>`;
      grid=`<div class="stack">${heading('锁屏 · 单色')}<div class="lock-stage">${actionHTML('widget','account-window',circle,'lock-circle',`style="--angle:${no?0:q.percent}%" aria-label="圆形余量：${label}"`)}${actionHTML('widget','account-window',rect,'lock-rect',`aria-label="矩形余量：${label}"`)}</div>${text('圆形 / 矩形 · 点按打开对应额度窗口。')}</div>`;
    }else{
      grid=`<div class="gallery${style==='tinted'?' tinted':''}"><section class="widget-group">${heading('主屏幕 · 小号')}<div class="widget-pair">${make('today','今日用量','小号','总览 · 今日摘要',usageTiny,'small-widget')}${make('next','下一次重置','小号','额度 · 对应窗口',reset,'small-widget')}</div>${make('account-window','账户额度','小号','额度 · 所选账户窗口',accountSmall,'small-widget')}</section><section class="widget-group">${heading('主屏幕 · 中号')}${make('today','今日用量','中号','总览 · 今日摘要',usageLarge)}${make('top','七日消耗 Top 3','中号',`七日趋势 · 11月${topDays[0].d}日`,top)}${make('accounts','账户额度','中号','额度 · 账户列表',accountMid)}</section><section class="widget-group">${heading('主屏幕 · 大号')}${make('heat','用量热力图','大号','总览 · 用量日历',heat,'big')}</section></div>`;
    }
    return toolbar()+head('小组件预览','点按小组件，打开对应的 App 页面。')+controls+settings+grid;
  }
  const pairChoices = () => `<div class="card settings-card">${row('pair-step','photo','从图片识别','','image')}${row('pair-step','manual','输入配对码','','keyboard')}</div>`;
  const pairGuide = () => `<div class="card hero pair-panel"><div class="pair-illustration" aria-hidden="true"><span class="bigmark">${ico('devices')}</span><span class="pair-path"></span>${ico('link')}<span class="pair-path"></span><span class="bigmark">${ico('phone')}</span></div>${separator}<h2>在电脑上创建邀请</h2>${text('在桌面 TokenMeter 的「设备 → 添加设备」创建邀请。','')}${meta('仅同步用量、估算费用与额度汇总','link')}</div>`;
  function pairing() {
    const step=state.pairStep;
    const hasBack=!['invite','done','connecting'].includes(step);
    const top=toolbar(tool('pair-close','','关闭','close'),{left:hasBack?btn('pair-step','invite','返回','back','chevron'):brand});
    const primary=(a,k,n,i='')=>btn(a,k,n,'button primary wide',i);
    const err={bad:['未识别到邀请','请换一张包含完整二维码的图片，或输入配对码。','重新选图','photo'],expired:['邀请已过期','请在电脑重新创建邀请，再扫码或输入新配对码。','返回添加方式','invite'],denied:['相机访问不可用','可以从图片识别，或使用配对码；不会重复请求相机权限。','输入配对码','manual']};
    if(step==='invite') return top+head('添加设备','通过桌面 TokenMeter 同步用量与额度。')+pairGuide()+`<div class="pair-steps">${primary('pair-scan','','打开相机','camera')}${pairChoices()}</div>`;
    if(step==='scan') return top+head('扫描邀请','请将手机对准桌面 TokenMeter 邀请。')+`<section class="pair-grid"><div class="scanner"><span class="scan-box">${ico('scan')}</span><span>将邀请二维码放入框内</span></div>${pairGuide()}</section>${meta('识别后会关闭相机并在电脑上核对。','link')}${pairChoices()}`;
    if(step==='photo') return top+head('选择图片','选择一张包含 TokenMeter 邀请二维码的图片。')+`<div class="photos" aria-label="最近照片">${Array.from({length:9},(_,i)=>actionHTML('pair-photo',i,ico(i===1?'scan':'image'),`photo${i===1?' invitation':''}`,`aria-label="${i===1?'TokenMeter 邀请截图':'照片 '+(i+1)}"`)).join('')}</div>${link('pair-step','manual','改用配对码')}`;
    if(step==='manual') return top+head('输入配对码','输入 12 位配对码，或粘贴邀请链接。')+`<form class="card pair-form" id="pair-entry" novalidate><label for="invitation"><b>配对码或邀请链接</b></label><input id="invitation" class="num" autocorrect="off" autocapitalize="characters" autocomplete="off" spellcheck="false" enterkeyhint="go" maxlength="160" value="${esc(state.entry)}" placeholder="XXXX-XXXX-XXXX" aria-invalid="${!!state.entryError}" aria-describedby="${state.entryError?'invite-error':'invite-help'}"><small class="meta" id="invite-help">不区分大小写；配对码仅在有效期内可用。</small>${state.entryError?`<p class="error-text" id="invite-error" role="alert">${esc(state.entryError)}</p>`:''}<button type="submit" class="button primary wide">${ico('arrow')}继续</button></form>`;
    if(err[step]){const [title,body,act,k]=err[step];return top+head(title)+notice(title,body,step==='bad'?'error':'warn')+primary('pair-step',k,act)+link('pair-step','invite','返回添加设备');}
    if(step==='verify') return top+head('在电脑上确认','核对两端显示的校验码，并在电脑上确认。')+`<div class="card hero pair-panel"><span class="bigmark">${ico('link')}</span><h2>工作室 Mac</h2><strong class="num token verification">384 219</strong>${meta('等待电脑确认 · 无需在此重复授权','clock')}</div>${btn('pair-close','','取消连接','button wide','close')}`;
    if(step==='connecting') return top+head('正在连接','电脑已确认，请保持设备在线。')+notice('正在建立只读连接','授权完成后会自动读取今日用量。','accent','refresh')+btn('pair-close','','取消连接','button wide','close');
    return top+head('设备已连接','连接已获授权，将自动读取用量。')+`<div class="card hero pair-panel"><span class="bigmark">${ico('check')}</span><h2>工作室 Mac</h2>${text('可读取 Token、估算费用与额度；不会读取对话内容。')}</div>${primary('pair-done','','返回总览','arrow')}`;
  }
  function evidence(q) {
    const hasDataset=q.id==='c5'&&['normal','empty','wait','price','token'].includes(state.quota);
    const intro=hasDataset?`<div class="evidence-intro">${text('11月25日 10:05 – 14:28（UTC+8） · 本轮及上一轮','small')}${text('只匹配同供应商、账户、额度池和窗口。每消耗 5 个百分点为一段：分项中位数 × 20 得到整窗，再 × 最新剩余比例得到当前余量。最多看本轮和前两轮，不超过 21 天。')}</div>`:`<div class="evidence-intro">${text('系统按同一供应商、账号、池和窗口取样；各维度独立估算。')}</div>`;
    if(!hasDataset) return [intro,notice('暂无可查看分段',q.reasons?.filter(Boolean).join('、')||'来源仅提供此窗口的汇总估算，未提供分段记录。')];
    const rows=D.segments.map(([a,b,time,round,t,c,excluded])=>{
      if(state.quota==='token') t=null;
      if(state.quota==='price') c=null;
      const why=excluded?`${excluded} · 未计入`:t==null&&c==null?'未计入':c==null?'仅计 Token':t==null?'仅计金额':'已计入';
      return `<div class="sample"><div class="row between"><strong class="num">${a} → ${b}%</strong><span class="meta">11/25 ${time} · ${round}</span></div><div class="row between"><span class="row"><b class="num ${t==null?'warn':'token'}">${t==null?'缺少 Token':token(t)}</b><b class="num ${c==null?'warn':'cost'}">${c==null?'缺少价格':eq(c)}</b></span>${badge(why,excluded?'neutral':t==null||c==null?'warn':'ok')}</div></div>`;
    }).join('');
    return [intro,`${heading('分段记录')}<p class="meta">7 段原始记录 · ${state.quota==='token'?0:5} 段计入 Token / ${state.quota==='price'?0:5} 段计入金额</p><div class="card samples">${rows}</div>`];
  }
  let modalFocus=null;
  const labelFor = x => `${x.provider} · ${x.account} · ${x.window}`;
  function drawModal() {
    const {type,id}=state.modal;
    let title='', context='', body='', pinned='', previous='';
    const name=D.sources[id]?.name;
    if(type.startsWith('path-')){
      ({title,context,body}=paths.showModal(type,id));
    }else if(type==='window'||type==='evidence'){
      const q=byId(id);
      context=labelFor(q);
      if(type==='window'){
        title='窗口详情';
        body=quotaCard(q,true)+`<div class="card settings-card">${row('evidence',q.id,'估算依据',q.id==='c5'?'分段记录':'查看来源','models')}</div>`;
      }else{title='估算依据'; [pinned,body]=evidence(q); previous=tool('window',q.id,'返回窗口详情','chevron');}
    } else if(type==='theme'){
      title='主题'; context='适用于 App 与小组件预览';
      body=`<div class="card settings-card">${[['system','跟随系统','devices'],['dark','深色','moon'],['light','浅色','sun']].map(([k,n,ic])=>row('theme',k,n,k===state.theme?'已选择':'',ic)).join('')}</div>`;
    } else if(type==='share'){
      title='分享周报'; context='按日期汇总的文字';
      body=`<textarea class="share-text" id="share-text" aria-label="周报文字" readonly>${esc(reportCopy())}</textarea><div class="actions">${btn('copy-share','','复制文字','button','check')}${typeof navigator.share==='function'?btn('system-share','','系统分享','button primary','share'):''}${btn('dismiss','','取消')}</div>`;
    }else if(type==='model-date'){
      title='选择记账日期'; context='2026 年 11 月';
      body=`<label for="model-date-select">记账日期</label><select class="date-input" id="model-date-select">${Array.from({length:25},(_,i)=>`<option value="${25-i}" ${state.modelDay===25-i?'selected':''}>11月${25-i}日${i===0?' · 今天':''}</option>`).join('')}</select>${btn('model-date-apply','','查看当日','button primary wide')}`;
    } else if(type==='source-actions'){
      title='管理设备授权'; context=name;
      body=`<div class="card settings-card">${id===state.source?row('retry-dismiss','','刷新用量','','refresh'):row('source-confirm',id,'切换来源','','link')}${row('source-remove',id,'解除配对','','close')}</div>`;
    } else if(type==='source-confirm'){
      title='切换来源'; context=`当前使用：${source()}`;
      body=notice(`将改用${name}`,'切换成功前保留已有读数。成功后只显示新来源，不累加重叠账目。','neutral','link')+btn('source-switch',id,`切换到${name}`,'button primary wide','link')+btn('dismiss','','取消','button wide');
    } else if(type==='source-switch'){
      title='正在切换来源'; context=name;
      body=notice('正在读取新来源',`当前仍展示${source()} · 11月25日 ${state.time} 的读数。`,'accent','refresh')+btn('dismiss','','取消切换','button wide');
    } else if(type==='source-switch-error'){
      title='无法切换来源';context=name;
      body=notice(`${name} 的连接路径都不可达`,'继续保留当前来源和上次读数。','warn','alert')+btn('dismiss','','关闭','button wide');
    } else if(type==='source-remove'){
      title='解除设备配对？'; context=name;
      body=text(`手机将停止从${name}读取数据并移除它的全部路径。不会删除电脑上的账本。`,'')+`<div class="actions">${btn('dismiss','','取消')}${btn('remove',id,'解除配对','button danger','close')}</div>`;
    } else if(type==='pair-cancel'){
      title='取消添加设备？'; body=text('取消后不会建立新的连接，已读取的用量保持不变。','')+`<div class="actions">${btn('dismiss','','继续配对')}${btn('pair-abort','','取消连接','button danger','close')}</div>`;
    }
    dialog.dataset.kind=type;
    dialog.innerHTML=`<div class="dialog-fixed"><div class="handle" aria-hidden="true"></div><header class="dialog-head">${previous}<div><h2 tabindex="-1" id="dialog-title">${title}</h2>${context?text(context):''}</div>${tool('dismiss','','关闭','close')}</header>${pinned}</div><div class="dialog-content">${body}</div>`;
  }
  const visible=e=>!!e&&e.getClientRects().length>0;
  function locator(e) {
    if(e?.id) return {id:e.id};
    if(!e?.dataset.a) return null;
    const matches = $$('[data-a]').filter(x=>x.dataset.a===e.dataset.a&&x.dataset.k===e.dataset.k&&visible(x));
    return {a:e.dataset.a,k:e.dataset.k,n:Math.max(0,matches.indexOf(e))};
  }
  function find(l) {
    if(l?.id) return document.getElementById(l.id);
    if(!l) return null;
    const f=$$('[data-a]').filter(x=>x.dataset.a===l.a&&x.dataset.k===l.k&&visible(x));
    return f[l.n]||f[0];
  }
  const say = s => {$('#announce').textContent=s;};
  function openModal(type,id,trigger) {
    if(!state.modal) modalFocus=locator(trigger||document.activeElement);
    state.modal={type,id}; drawModal();
    if(!dialog.open) dialog.showModal();
    $('#dialog-title').focus({preventScroll:true});
  }
  function closeModal({cancel=true,focus=true}={}) {
    const type=state.modal?.type;
    if(cancel&&type==='source-switch'){state.task++;state.operation='';}
    state.modal=null;
    if(dialog.open) dialog.close();
    const restore=find(modalFocus);
    modalFocus=null;
    if(focus&&visible(restore)) restore.focus({preventScroll:true});
  }
  function setTheme(theme) {
    state.theme=theme;
    el.dataset.theme=theme==='system'?lightPreference.matches?'light':'dark':theme;
  }
  const paths=createRoutePreview({sources:D.sources,state,$,esc,ico,btn,actionHTML,tool,link,badge,separator,text,head,heading,row,notice,toolbar,go,back,render,openModal,closeModal,say,connectionRows});
  const screens={overview, devices:devicesPage, quotas, settings:settingsPage, device:deviceDetail, model:modelDetail, models:modelsPage, report, widgets:widgetsPage, pair:pairing, routes:paths.page, 'route-form':paths.formPage,'route-order':paths.reorderPage};
  function nav() {
    const page=state.route.page;
    const active=tabs.some(([k])=>k===page)?page:page==='widgets'?'settings':['device','routes','route-form','route-order'].includes(page)?'devices':page==='models'||page==='model'?'models':'overview';
    const render=(selected)=> ([k,n,ic])=>actionHTML(tabs.some(([key])=>key===k)?'tab':'page',k,`${ico(ic)}<span>${n}</span>`,'tab',selected===k?'aria-current="page"':'');
    $('#nav').innerHTML=`<div class="tabs">${tabs.map(render(active==='models'?'overview':active)).join('')}</div>`;
    $('#rail').innerHTML=`${brand}<nav aria-label="主要导航">${tabs.map(render(active)).join('')}${separator}<p class="meta small v-pad">快速查看</p>${render(active)(['models','模型排行','models'])}</nav>${meta(source(),'link')}`;
  }
  function render({top,focus,anchor='',preserve=true}={}) {
    const oldTop=scroller.scrollTop, current=preserve?locator(document.activeElement):null, page=state.route.page;
    $('#app').dataset.page=page;
    nav();
    view.innerHTML=page==='model'&&state.route.fromRank&&wide.matches?modelsPage():screens[page]();
    scroller.scrollTop=top??oldTop;
    if(anchor){const target=document.getElementById(anchor); if(target){target.scrollIntoView({block:'start'});target.focus({preventScroll:true});}}
    else if(focus==='heading') $('h1',view)?.focus({preventScroll:true});
    else if(focus==='manual') $('#invitation')?.focus({preventScroll:true});
    else if(focus||current) find(focus||current)?.focus({preventScroll:true});
  }
  function go(route,trigger,anchor='') {
    stack.push({route:state.route,top:scroller.scrollTop,focus:locator(trigger||document.activeElement)});
    state.route=route; render({top:0,focus:'heading',anchor,preserve:false});
  }
  function back() {
    const item=stack.pop(); state.route=item?.route||{page:'overview'};
    render({top:item?.top||0,focus:item?.focus||'heading',preserve:false});
  }
  const tabPositions=new Map();
  function setTab(page,trigger) {
    const top=state.route.page;
    if(tabs.some(([k])=>k===top)) tabPositions.set(top,scroller.scrollTop);
    stack.length=0; state.route={page}; render({top:tabPositions.get(page)||0,focus:locator(trigger)||'heading',preserve:false});
  }
  function ensureSource(){
    if(!state.paired.length) state.paired=['desk','backup'];
    if(!state.source) state.source=state.paired[0];
    if(!state.time) state.time=D.sources[state.source].time;
  }
  function resetNotice(msg){
    state.notice=msg; render(); say(msg);
    setTimeout(()=>{if(state.notice===msg){state.notice='';render();}},2800);
  }
  function readAgain() {
    if(state.refreshing||state.connection==='first') return;
    if(state.connection==='unpaired'){startPair();return;}
    const before=state.connection,id=++state.task;
    state.refreshing=true; state.notice=''; render();
    setTimeout(()=>{
      if(id!==state.task) return;
      state.refreshing=false;
      if(before==='noCache'||before==='failed'||pathUnavailable()){say('刷新失败，请检查来源设备。');render(); return;}
      state.connection=before==='zero'?'zero':'online';
      state.time=state.source==='backup'?'14:37':'14:36';
      $('#preview-connection').value=state.connection;
      resetNotice('读取已更新');
    },475);
  }
  function switchSource(id) {
    state.operation='switch'; openModal('source-switch',id);
    const version=++state.task;
    setTimeout(()=>{
      if(version!==state.task||state.operation!=='switch') return;
      state.operation='';state.refreshing=false;
      if(!paths.available(id)){openModal('source-switch-error',id);return;}
      state.source=id;state.time=D.sources[id].switched||'14:35';state.connection='online';
      $('#preview-connection').value='online';closeModal({cancel:false});resetNotice(`已切换到${source()}`);
    },680);
  }
  function removeSource(id) {
    state.task++;state.refreshing=false;state.paired=state.paired.filter(k=>k!==id);
    if(id===state.source){state.source=state.paired[0]||null;state.time=D.sources[state.source]?.time||'';state.connection=state.source?'online':'unpaired';}
    $('#preview-connection').value=state.connection;
    paths.reset(id);closeModal();
    if(state.route.page==='routes'&&state.route.id===id) back();
    resetNotice('已解除设备配对');
  }
  function startPair(trigger) {
    state.task++;state.refreshing=false;state.pairStep='invite';state.entry='';state.entryError='';
    go({page:'pair'},trigger);
  }
  function stepPair(step,edit=false) {
    state.task++;state.pairStep=step;
    render({top:0,focus:edit?'manual':'heading',preserve:false});
  }
  function timedPair(action,delay){
    let v=++state.task;
    const poll=()=>{
      if(v!==state.task||state.route.page!=='pair')return;
      if(state.modal?.type==='pair-cancel'){setTimeout(poll,350);return;}
      action();
    };
    setTimeout(poll,delay);
  }
  function acceptInvitation() {
    if(state.pairMode==='expired'){stepPair('expired');return;}
    if(state.pairMode==='invalid'){stepPair('bad');return;}
    stepPair('verify');
    timedPair(()=>{stepPair('connecting');timedPair(()=>stepPair('done'),650);},1750);
  }
  function startScan(){
    if(state.pairMode==='denied'){stepPair('denied');return;}
    stepPair('scan'); timedPair(acceptInvitation,1050);
  }
  function pairComplete() {
    if(!state.paired.includes('desk')) {state.paired.push('desk');paths.reset('desk');}
    state.source='desk';state.time=D.sources.desk.time;
    state.connection='first';state.notice='';
    $('#preview-connection').value='first';
    setTab('overview');
    const version=++state.task;
    setTimeout(()=>{if(version!==state.task)return;if(pathUnavailable()){state.connection='noCache';$('#preview-connection').value='noCache';render();return;}state.connection='online';$('#preview-connection').value='online';resetNotice('首次读取完成');},900);
  }
  function widgetLink(k,trigger){
    if(state.connection==='unpaired'){startPair(trigger);return;}
    if(noData()){go({page:'devices'},trigger,'connections');return;}
    if(k==='accounts'){go({page:'quotas'},trigger,'account-list');return;}
    if(k==='next'||k==='account-window'){
      const id=k==='next'?upcoming()[0].id:state.widgetAccount;
      go({page:'quotas'},trigger);openModal('window',id,$(`[data-a="window"][data-k="${id}"]`,view));return;
    }
    if(k==='top') state.trendDay=Array.from({length:7},(_,i)=>19+i).reduce((a,b)=>reading(a)[0]>=reading(b)[0]?a:b);
    go({page:'overview'},trigger,k==='today'?'today':k==='top'?'trend':'month');
  }
  document.addEventListener('click',async ev=>{
    const b=ev.target.closest('[data-a]'); if(!b) return;
    const {a,k}=b.dataset;
    if(paths.handle(a,k,b))return;
    switch(a){
      case 'tab': setTab(k,b);return;
      case 'page': if(k==='models'&&['models','model'].includes(state.route.page))return; go({page:k},b);return;
      case 'back': back();return;
      case 'connections': go({page:'devices',fromSettings:true},b,'connections');return;
      case 'device': go({page:'device',id:k},b);return;
      case 'model': {
        const fromRank=['models','model'].includes(state.route.page);
        state.modelSelected=Number(k);
        if(state.route.page==='model'&&fromRank&&wide.matches){state.route={...state.route,id:k};render();return;}
        go({page:'model',id:k,day:fromRank?state.modelDay:25,fromRank},b,fromRank&&wide.matches?'model-detail':'');return;
      }
      case 'refresh': readAgain(); return;
      case 'retry-dismiss': closeModal();readAgain();return;
      case 'dismiss': closeModal();return;
      case 'window': case 'evidence': case 'source-actions': case 'source-confirm': case 'source-remove': case 'model-date': case 'share': openModal(a,k,b);return;
      case 'model-date-apply': state.modelDay=Number($('#model-date-select').value); closeModal(); render();return;
      case 'source-switch': switchSource(k);return;
      case 'remove': removeSource(k);return;
      case 'theme-menu': openModal('theme','',b);return;
      case 'theme': setTheme(k);closeModal();render();say('已更新主题');return;
      case 'theme-quick': setTheme(el.dataset.theme==='dark'?'light':'dark');render();say(el.dataset.theme==='dark'?'已切换为深色':'已切换为浅色');return;
      case 'metric': state.metric=k; break;
      case 'trend-day': state.trendDay=Number(k); break;
      case 'calendar-day': state.calendarDay=Number(k); break;
      case 'range': state.range=Number(k); break;
      case 'rank-metric': state.rankMetric=k; break;
      case 'detail-metric': state.detailMetric=k; break;
      case 'group': state.group=k; break;
      case 'widget-style': state.widgetStyle=k; break;
      case 'widget': widgetLink(k,b);return;
      case 'pair': startPair(b);return;
      case 'pair-step': stepPair(k,k==='manual');return;
      case 'pair-scan': startScan();return;
      case 'pair-photo': k==='1'?acceptInvitation():stepPair('bad');return;
      case 'pair-close': if(state.pairStep==='invite'){state.task++;back();}else if(state.pairStep==='done')pairComplete();else openModal('pair-cancel','',b);return;
      case 'pair-abort': state.task++;closeModal({focus:false});back();return;
      case 'pair-done': pairComplete();return;
      case 'copy-share': {
        const box=$('#share-text');
        try{if(!navigator.clipboard)throw new Error('clipboard unavailable');await navigator.clipboard.writeText(box.value);say('已复制周报文字');b.textContent='已复制';}
        catch{box.focus();box.select();say('已选中文字，可使用复制快捷键。');}return;
      }
      case 'system-share': try{await navigator.share({title:'TokenMeter 周报',text:reportCopy()});closeModal();}catch{if(state.modal?.type==='share')b.focus();}return;
      default:return;
    }
    render({focus:locator(b)});
  });
  document.addEventListener('submit',ev=>{
    if(paths.submit(ev))return;
    if(ev.target.id!=='pair-entry')return;ev.preventDefault();
    state.entry=$('#invitation').value.trim();
    const normalized=state.entry.replace(/[\s-]+/g,'').toUpperCase();
    if(normalized==='K7DTW94QM2RJ'||state.entry==='tokenmeter://pair/preview')acceptInvitation();
    else {state.entryError='请输入有效的 12 位配对码或邀请链接。';render({focus:'manual'});}
  });
  document.addEventListener('input',ev=>{
    if(ev.target.id==='invitation')state.entry=ev.target.value;
    if(ev.target.id==='path-address')paths.updateField(ev.target);
  });
  document.addEventListener('change',ev=>{
    const v=ev.target.value;
    switch(ev.target.id){
      case 'preview-connection':
        state.task++;state.operation='';state.refreshing=false;state.connection=v;state.notice='';
        if(v==='unpaired'){
          state.paired=[];state.source=null;state.time='';
          if(['routes','route-form','route-order'].includes(state.route.page)){setTab('devices');return;}
        }else ensureSource();
        break;
      case 'preview-network': paths.setNetwork(v);break;
      case 'path-type': paths.updateField(ev.target);return;
      case 'preview-quota': state.quota=v; break;
      case 'preview-pair': state.pairMode=v; break;
      case 'preview-coverage': state.coverage=v;break;
      case 'preview-contrast': el.toggleAttribute('data-contrast',ev.target.checked);return;
      case 'preview-large': el.toggleAttribute('data-large',ev.target.checked);return;
      case 'calendar-select': state.calendarDay=Number(v);break;
      case 'widget-device': state.widgetDevice=v;break;
      case 'widget-account': state.widgetAccount=v;break;
      default:return;
    }
    render();
  });
  dialog.addEventListener('cancel',ev=>{ev.preventDefault();closeModal();});
  dialog.addEventListener('click',ev=>{if(ev.target!==dialog) return; const r=dialog.getBoundingClientRect();if(ev.clientX<r.left||ev.clientX>r.right||ev.clientY<r.top||ev.clientY>r.bottom)closeModal();});
  let pullDown=null, dragSheet=null;
  scroller.addEventListener('touchstart',ev=>{pullDown=scroller.scrollTop<=0&&['overview','devices','quotas'].includes(state.route.page)?ev.touches[0].clientY:null;},{passive:true});
  scroller.addEventListener('touchend',ev=>{if(pullDown!=null&&scroller.scrollTop<=0&&ev.changedTouches[0].clientY-pullDown>76)readAgain();pullDown=null;},{passive:true});
  dialog.addEventListener('pointerdown',ev=>{dragSheet=ev.target.closest('.dialog-fixed')&&!ev.target.closest('button')?ev.clientY:null;});
  dialog.addEventListener('pointerup',ev=>{if(dragSheet!=null&&!matchMedia('(min-width:650px)').matches&&ev.clientY-dragSheet>62)closeModal();dragSheet=null;});
  lightPreference.addEventListener('change',()=>{if(state.theme==='system'){setTheme('system');render();if(state.modal)drawModal();}});
  wide.addEventListener('change',()=>{if(state.route.page==='model'&&state.route.fromRank)render();});
  const param = new URLSearchParams(location.search);
  for(const [id,key] of [['preview-connection','state'],['preview-quota','quota'],['preview-pair','pair'],['preview-coverage','coverage'],['preview-network','network'],['preview-route-check','verify']]){
    const value=param.get(key), select=$('#'+id);
    if([...select.options].some(o=>o.value===value)){select.value=value; select.dispatchEvent(new Event('change',{bubbles:true}));}
  }
  if(['dark','light','system'].includes(param.get('theme')))setTheme(param.get('theme'));
  if(param.get('page')==='connections'){
    state.route={page:'devices'};render({top:0,anchor:'connections'});
  }else if(param.get('page')==='routes'&&state.paired.includes('desk')){
    stack.push({route:{page:'devices'},top:0,focus:{a:'path-open',k:'desk'}});
    state.route={page:'routes',id:'desk'};render({top:0,focus:'heading'});
  }else render({top:0});
})();
