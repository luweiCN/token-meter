/* Fictional connection model for the preview. There are no network requests. */
const ROUTES = (() => {
  const types = {
    lan: {name:'局域网 IP', icon:'wifi', example:'192.168.1.24:47732', latency:8},
    tailip: {name:'Tailscale IP', icon:'network', example:'100.101.24.8:47732', latency:37},
    taildns: {name:'Tailscale 域名', icon:'globe', example:'studio.taildemo.ts.net:47732', latency:41},
    ddns: {name:'DDNS / 自定义域名', title:'DDNS 域名', icon:'globe', example:'mac.home.example:47732', latency:62},
    relay: {name:'TokenMeter 中继', icon:'relay', example:'由配对自动添加', latency:128},
  };
  const fresh = (host) => {
    const ids = host === 'desk' ? ['lan','tailip','taildns','relay'] : ['relay'];
    const entries = ids.map(id=>({id,type:id,address:types[id].example,latency:types[id].latency+(host==='backup'?10:0)}));
    return {entries, active:ids[0], mode:'auto', lastTest:'14:32', feedback:'', testing:false};
  };
  function reading(entry, network) {
    if(network==='down'||network==='away'&&entry.type==='lan'||network==='relay'&&entry.type!=='relay') return null;
    if(network==='tailfast'){
      if(entry.type==='lan') return 93;
      if(entry.type==='tailip') return 30;
    }
    return entry.latency;
  }
  function choose(entries, network, mode, current, allowRebalance=false) {
    const usable = entries.map(e=>({id:e.id,latency:reading(e,network)})).filter(r=>r.latency!=null);
    if(mode==='ordered') return usable[0]?.id??null;
    const best = [...usable].sort((a,b)=>a.latency-b.latency)[0];
    const active = usable.find(r=>r.id===current);
    if(!active || allowRebalance&&active.latency-best.latency>=12) return best?.id??null;
    return active.id;
  }
  function normalize(input, type) {
    const match=input.trim().match(/^(\[[\da-f:.]+\]|[a-z0-9.-]+):(\d{1,5})$/i);
    if(!match || Number(match[2])<1 || Number(match[2])>65535) return '';
    const raw=match[1].toLowerCase().replace(/\.$/,'');
    const v4=/^\d+\.\d+\.\d+\.\d+$/.test(raw)&&raw.split('.').every(x=>String(Number(x))===x&&Number(x)<=255);
    const v6=raw.startsWith('[');
    let hostname='';
    try { hostname=new URL('https://'+raw).hostname; } catch {return '';}
    if(type==='lan'||type==='tailip'){
      if(!v4&&!v6)return '';
    }else if(v4||v6||!raw.split('.').every(s=>/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/i.test(s))||raw.length>253||!raw.includes('.'))return '';
    return `${hostname}:${Number(match[2])}`;
  }
  return {types,fresh,reading,choose,normalize};
})();
