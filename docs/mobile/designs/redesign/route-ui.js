/* Route screens and deterministic controls for the TokenMeter prototype. */
function createRoutePreview(ui) {
  'use strict';
  const {sources,state,$,esc,ico,btn,actionHTML,tool,link,badge,separator,text,head,heading,row,notice,toolbar,
    go,back,render,openModal,closeModal,say,connectionRows} = ui;
  const books=Object.fromEntries(Object.keys(sources).map(k=>[k,ROUTES.fresh(k)]));
  const types=ROUTES.types;
  let network='home', form=null, serial=0;
  const drafts={};
  const typeName = t => types[t].title||types[t].name;
  const delay = entry => entry?ROUTES.reading(entry,network):null;
  const strategy = key => books[key].mode==='auto'?'自动择优':'按优先级';
  const active = key => books[key]?.entries.find(r=>r.id===books[key].active);
  const available = key => !!active(key);
  const sourceName = key => sources[key].name;
  const marked = (key,id) => books[key].entries.find(r=>r.id===id);
  const describe = key => `${active(key)?typeName(active(key).type):'所有路径不可达'} · ${books[key].entries.length} 条路径`;

  function settle(key,recheck=false) {
    const b=books[key], prior=active(key);
    b.active=ROUTES.choose(b.entries,network,b.mode,b.active,recheck);
    if(b.active===prior?.id) return '';
    if(!b.active) return '';
    const next=typeName(active(key).type);
    return prior?`已自动切换到 ${next}`:`已恢复连接 · ${next}`;
  }
  function reset(key) {
    books[key]=ROUTES.fresh(key);
    settle(key,true);
  }
  function setNetwork(value) {
    network=value;
    for(const key of Object.keys(books)) {
      const b=books[key], before=b.active;
      b.feedback=settle(key,true);
      b.lastTest='14:34';
      if(key===state.source&&b.active!==before) say(b.feedback||'所有路径均不可达，保留最近一次读数。');
    }
  }
  function hero(key) {
    const p=active(key), b=books[key];
    const number=delay(p);
    const why=!p?'同一台设备的路径都未响应；没有切换数据来源。':b.mode==='auto'?'根据最近的已验证连接延迟选择。':'使用列表中优先级最高的可达路径。';
    return `<section class="card hero route-hero" aria-label="当前连接状态"><div class="row between"><span class="row route-health ${p?'live':'warn'}">${ico(p?'shield':'alert')}<b>${p?'已连接':'暂时离线'}</b></span>${badge(strategy(key),'accent',b.mode==='auto'?'bolt':'order')}</div>${separator}<div class="row between route-read"><div><span class="meta">${p?'当前路径':'数据状态'}</span><h2>${p?typeName(p.type):'保留上次读数'}</h2></div><strong class="route-delay num ${p?'token':'muted'}">${number!=null?`${number} ms`:'—'}</strong></div>${text(why,'meta small')}</section>`;
  }
  const routeBody=(r,on)=>{
    const ms=delay(r), status=on?'当前使用':ms==null?'不可达':'可用';
    return `<span class="mark route-mark ${on?'on':''}">${ico(types[r.type].icon)}</span><span class="route-label"><b>${typeName(r.type)}</b><small class="meta num">${esc(r.address)}</small></span><span class="route-result"><b class="num ${on?'token':ms==null?'warn':''}">${ms==null?'—':`${ms} ms`}</b><small class="meta ${on?'route-live':ms==null?'warn':''}">${status}</small></span>`;
  };
  function pathList(key) {
    const b=books[key];
    const order=b.mode==='ordered'&&b.entries.length>1?link('path-reorder',key,'编辑') : '';
    return `<section class="stack">${heading('连接路径',order)}<div class="card settings-card route-paths">${b.entries.map(r=>actionHTML('path-options',r.id,routeBody(r,r.id===b.active)+ico('chevron'),'route-line row',`data-path="${r.id}" ${r.id===b.active?'data-active':''}`)).join('')}${row('path-add','','添加路径','','plus')}</div></section>`;
  }
  function page() {
    const key=state.route.id, b=books[key];
    const isActive=key===state.source;
    const latest=isActive&&state.time?`上次成功读取 · 11月25日 ${state.time}。`:'';
    let feedback='';
    if(b.testing) feedback=notice('正在测试路径','正在检查同一台设备的路径，保留已有读数。','accent','refresh');
    else if(!b.active) feedback=notice('所有路径均不可达',`${latest}恢复连接后可继续读取。`,'warn','alert',btn('path-check',key,'重试','button wide','refresh'));
    else if(b.feedback) feedback=notice(b.feedback,b.feedback.startsWith('已添加')?'已验证为同一台设备，可在失联时作为备用。':b.feedback.startsWith('已移除')?'只移除了这条路径，设备授权不变。':'仍是同一份账本；测试连接不会刷新用量。',b.feedback.startsWith('已自动')?'accent':'ok',b.feedback.startsWith('已自动')?'link':'check');
    const switches=`<div class="card settings-card">${row('path-strategy','','连接策略',strategy(key),'branch')}${row('path-check',key,b.testing?'正在测试路径':'测试全部路径','','activity')}</div>`;
    const manage=`<section class="stack">${heading('数据来源')}<div class="card settings-card">${!isActive?row('source-confirm',key,'使用这台设备作为来源','','link'):''}${row('source-actions',key,'管理设备授权','','shield')}</div></section>`;
    const body=`<div class="stack route-main">${hero(key)}${feedback}${pathList(key)}${switches}${text(`上次测试 · ${b.lastTest}。延迟不是下载速度；测试路径不会刷新用量。`)}${manage}</div>`;
    return toolbar(tool('path-check',key,'测试全部路径','refresh'),{backName:'我的连接'})+head(sourceName(key),'连接详情 · 只读授权')+`<div class="route-workspace"><div class="route-peer-list">${connectionRows()}</div>${body}</div>`;
  }
  function reorderPage() {
    const key=state.route.id, list=drafts[key];
    if(!list) return '';
    return toolbar('',{backName:'连接路径'})+head('编辑路径',`${sourceName(key)} · ${list.length} 条路径`)+notice('按优先级','从上到下选择第一条可用路径。断开时，自动尝试下一条。','accent','order')+`<ol class="card route-order settings-card">${list.map((r,i)=>`<li class="route-order-line row"><span class="num token" aria-hidden="true">0${i+1}</span><span class="route-label"><b>${typeName(r.type)}</b><small class="meta num">${esc(r.address)}</small></span><span class="row route-order-controls">${btn('path-up',r.id,'','tool','up',`aria-label="上移 ${typeName(r.type)}" ${i===0?'aria-disabled="true"':''}`)}${btn('path-down',r.id,'','tool','down',`aria-label="下移 ${typeName(r.type)}" ${i===list.length-1?'aria-disabled="true"':''}`)}</span></li>`).join('')}</ol>`+btn('path-order-done','','完成','button primary wide','check');
  }
  function formPage() {
    const key=state.route.id;
    const {type,value,stage,result,edit,error}=form;
    const title=edit?'编辑路径':'添加路径';
    const hint=type==='lan'||type==='tailip'?'输入 IP 和端口；IPv6 地址请加方括号。':'输入桌面 TokenMeter 显示的连接域名和端口。';
    const disabled=['verified','testing'].includes(stage)?'disabled':'';
    const feedback=stage==='verified'?notice(`已验证为${sourceName(key)}`,`最近连接测试 · ${result.latency} ms。可以保存这条路径。`,'ok','shield'):
      stage==='testing'?notice('正在验证连接','核对已配对的设备身份，不会刷新用量。','accent','refresh'):
        stage==='error'?`<div id="route-error">${notice(error.title,error.body,'error',error.icon||'alert')}</div>`:'';
    const actions=stage==='verified'?btn('path-save','','保存路径','button primary wide','check')+btn('path-edit-input','','修改地址','button wide',''):
      stage==='testing'?btn('path-edit-input','','取消测试','button wide','close'):
        `<button type="submit" class="button primary wide">${ico('activity')}${stage==='error'?'重新测试':'测试连接'}</button>`;
    return toolbar('',{backName:'连接路径'})+head(title,`${sourceName(key)} · 使用已有的只读授权`)+`<form id="path-form" class="stack" novalidate><div class="card route-form-controls"><label class="route-type" for="path-type"><b>路径类型</b><select id="path-type" ${disabled}>${Object.entries(types).filter(([t])=>t!=='relay').map(([t,x])=>`<option value="${t}" ${t===type?'selected':''}>${x.name}</option>`).join('')}</select></label><label for="path-address"><b>IP 或域名（含端口）</b></label><input type="text" id="path-address" class="num" value="${esc(value)}" placeholder="${types[type].example}" ${disabled} inputmode="url" enterkeyhint="go" autocomplete="off" autocapitalize="off" spellcheck="false" maxlength="263" aria-describedby="path-hint ${stage==='error'?'route-error':''}" aria-invalid="${stage==='error'}"><p id="path-hint" class="meta small">${hint}</p>${separator}${text(`地址必须指向${sourceName(key)}；换用新路径不需要重新配对。`)}</div>${feedback}${actions}</form>${text('只有验证为同一台设备后，才可以保存路径。')}`;
  }
  function showModal(type,id) {
    const k=state.route.id, b=books[k], source=sourceName(k), entry=marked(k,id);
    if(type==='path-strategy'){
      const opts=[['auto','自动择优','在可达且已验证的路径中优先选择延迟较低的一条，不因短暂波动切换。','bolt'],['ordered','按优先级','按列表顺序尝试第一条可用路径。断开后继续尝试下一条。','order']];
      const html=opts.map(([key,n,desc,ic])=>actionHTML('path-mode',key,`<span class="row"><span class="token">${ico(ic)}</span><b>${n}</b>${b.mode===key?ico('check'):''}</span>${text(desc)}`,'route-option',`aria-pressed="${b.mode===key}"`)).join('');
      return {title:'连接策略',context:`仅适用于${source}`,body:html+text('两种模式均只连接已授权的同一台设备。')};
    }
    if(type==='path-options'&&entry){
      const label=typeName(entry.type);
      const body=`<div class="card settings-card">${entry.type==='relay'?text('中继由配对添加，不能手动更改地址。','meta v-pad'):row('path-edit',id,'编辑地址','','branch')}${row('path-remove',id,'移除路径','','close')}</div>`;
      return {title:label,context:`${source} · ${entry.address}`,body};
    }
    if(type==='path-remove'&&entry){
      const only=b.entries.length<=1;
      return {title:only?'保留至少一条路径':'移除这条路径？',context:`${source} · ${typeName(entry.type)}`,body:only?`${text('请先添加另一条路径。要撤销整台设备的授权，请使用「管理设备授权」。','')}${btn('dismiss','','知道了','button primary wide')}`:
        `${text('只移除这个连接地址，不会解除配对或删除此设备的账本。', '')}<div class="actions">${btn('dismiss','','取消')}${btn('path-delete',id,'移除路径','button danger','close')}</div>`};
    }
    return {title:'路径不存在',context:source,body:btn('dismiss','','关闭')};
  }
  function testAll(k) {
    const b=books[k]; if(b.testing)return;
    b.testing=true; render();
    setTimeout(()=>{b.testing=false;b.lastTest='14:34';b.feedback=settle(k,true)||(available(k)?'路径测试完成':'');if(state.route.page==='routes'&&state.route.id===k){render();say(b.feedback||'所有路径均不可达');}},520);
  }
  function beginForm(k,edit,trigger) {
    form={type:edit?.type||'ddns',value:edit?.address||'',edit:edit?.id,stage:'edit',result:null,error:null};
    go({page:'route-form',id:k},trigger);
  }
  function submit(event) {
    if(event.target.id!=='path-form') return false;
    event.preventDefault();
    if(form.stage==='testing'||form.stage==='verified') return true;
    const path=form, k=state.route.id, b=books[k];
    const value=$('#path-address').value;
    const norm=ROUTES.normalize(value,path.type);
    const duplicate=b.entries.some(r=>r.id!==path.edit&&r.address===norm);
    path.value=value;
    if(!norm||duplicate){
      path.error={title:duplicate?'地址已添加':'请检查输入地址',body:duplicate?'此地址已属于这台设备，不需要再次添加。':'请填写完整、有效的地址和端口，不能包含协议或路径。'};
      path.stage='error';render({focus:{id:'path-address'}});return true;
    }
    const counter=++serial;
    path.stage='testing';render({focus:{a:'path-edit-input',k:''}});
    setTimeout(()=>{
      if(counter!==serial||state.route.page!=='route-form'||form!==path) return;
      const scenario=$('#preview-route-check').value;
      const candidate={id:path.edit||`custom-${counter}`,type:path.type,address:norm,latency:types[path.type].latency};
      if(scenario==='mismatch') path.error={title:`此地址不是${sourceName(k)}`,body:'连接到的是另一台设备。路径未保存；请确认地址与端口。',icon:'shield'};
      else if(scenario==='unreachable'||delay(candidate)==null) path.error={title:'无法连接此地址',body:'请检查地址、端口与网络后重试；保留当前连接。'};
      else if(scenario==='blocked') path.error={title:'设备拒绝读取授权',body:'不会保存此路径。请在电脑核对这台手机的只读授权。',icon:'shield'};
      else {path.error=null;path.result=candidate;}
      path.stage=path.error?'error':'verified';
      render({focus:path.error?{id:'path-address'}:{a:'path-save',k:''}});
    },630);
    return true;
  }
  function updateField(input) {
    if(!form) return;
    if(input.id==='path-address') form.value=input.value;
    if(input.id==='path-type'){
      form.type=input.value;form.stage='edit';form.error=null;
      render({focus:{id:'path-type'}});
    }
  }
  function handle(a,id,trigger) {
    if(!a.startsWith('path-'))return false;
    if(a==='path-open'){
      if(!state.paired.includes(id)||state.route.page==='routes'&&state.route.id===id)return true;
      if(state.route.page==='routes'){state.route={page:'routes',id};render({top:0,focus:'heading'});}
      else go({page:'routes',id},trigger);
      return true;
    }
    const k=state.route.id,b=books[k];
    switch(a){
      case 'path-check': testAll(id||k); break;
      case 'path-strategy': case 'path-options': case 'path-remove': openModal(a,id,trigger);break;
      case 'path-mode': b.mode=id; b.feedback=settle(k,true); closeModal();render();say(`已改用${strategy(k)}`);break;
      case 'path-add': beginForm(k,null,trigger);break;
      case 'path-edit': {
        const initial=marked(k,id);closeModal();beginForm(k,initial,document.activeElement);break;
      }
      case 'path-edit-input': serial++;form.stage='edit';form.error=null;render({focus:{id:'path-address'}});break;
      case 'path-save': {
        if(form.stage!=='verified'||!form.result)return true;
        const changed=!!form.edit;
        if(changed) b.entries=b.entries.map(r=>r.id===form.edit?form.result:r);
        else b.entries.push(form.result);
        const n=typeName(form.result.type);
        settle(k,false);b.feedback=`${changed?'已更新':'已添加'} ${n}`;
        back();say(b.feedback);break;
      }
      case 'path-delete':
        if(b.entries.length>1){b.entries=b.entries.filter(r=>r.id!==id);settle(k,false);b.feedback='已移除路径';closeModal({focus:false});render({focus:'heading'});say(b.feedback);}break;
      case 'path-reorder': drafts[k]=[...b.entries];go({page:'route-order',id:k},trigger);break;
      case 'path-up': case 'path-down': {
        const list=drafts[k], i=list.findIndex(r=>r.id===id), j=i+(a==='path-up'?-1:1);
        if(i>=0&&j>=0&&j<list.length){[list[i],list[j]]=[list[j],list[i]];render({focus:{a,k:id}});say(`已移到第 ${j+1} 条`);}break;
      }
      case 'path-order-done': b.entries=drafts[k];b.feedback=settle(k,false)||'优先级已保存';delete drafts[k];back();say(b.feedback);break;
    }
    return true;
  }
  return {available,reset,describe,setNetwork,page,reorderPage,formPage,showModal,submit,updateField,handle};
}
