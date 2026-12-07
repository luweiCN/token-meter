/* TokenMeter 的虚构数据；热图色阶来自桌面共用 token-heatmap-bands.json。 */
const HEATMAP = [
  {
    "minimumTokens":0,
    "dark":"#032138",
    "light":"#e9f1f7"
  },
  {
    "minimumTokens":1,
    "dark":"#4d7c97",
    "light":"#5289ac"
  },
  {
    "minimumTokens":100000000,
    "dark":"#4c8dd8",
    "light":"#3476be"
  },
  {
    "minimumTokens":300000000,
    "dark":"#2ba2b5",
    "light":"#00798f"
  },
  {
    "minimumTokens":600000000,
    "dark":"#45b68b",
    "light":"#087559"
  },
  {
    "minimumTokens":1000000000,
    "dark":"#d0ad48",
    "light":"#866200"
  },
  {
    "minimumTokens":2000000000,
    "dark":"#f4a5a0",
    "light":"#b82f39"
  }
];
const FIXTURE = {
  today: 25,
  october: [[33.21,13.50],[16.00,11.34],[57.12,26.28],[0,0],[42.89,19.82]],
  recent: [[18.72,9.40],[34.68,22.10],[12.46,6.20],[52.80,34.80],[21.34,10.60],[42.16,27.32],[28.54,19.18]],
  early: [[16.84,9.52],[125,13.45],[22.60,6.35],[760,76],[2120,212],[130,13],[0,0],[22,10.20],[315,31.50],[121,12.10],null,[7.12,3.10],[1100,110],[164,16.40],[null,15],[23,14],[24,18],[25,16]],
  sources: {
    desk: {name:'工作室 Mac', time:'14:32'},
    backup:{name:'备用 Mac', time:'13:18', switched:'14:35'}
  },
  modelNames: ['GPT-5 Codex','Claude Sonnet 4.5','Gemini 2.5 Pro'],
  devices: ['工作室 Mac','随身 MacBook'],
  matrices: {
    desk: [[[8.80,5.74],[5.46,4.38],[4.06,1.92]],[[3.60,2.44],[4.00,3.24],[2.62,1.46]]],
    backup: [[[6.80,4.44],[4.22,3.47],[4.40,2.39]],[[3.20,2.18],[3.98,3.19],[1.60,.75]]],
    priorDay: [[[14,9.5],[8.3,8.76],[4.66,null]],[[7.4,4.9],[4.46,4.16],[3.34,null]]],
    weekToDate: [[[27.42,18.10],[17.14,13.48],[11.58,4.80]],[[12.58,7.10],[13.98,6.52],[9.34,7.10]]]
  },
  priorWeek: [[23,14],[24,18],[25,16]],
  projects: [{name:'TokenMeter',agent:'Codex',ids:[1,2,3,4,5,6,7,8]}, {name:'工作台',agent:'Claude Code',ids:[12,13,14,15,16]}, {name:'原型验证',agent:'Codex',ids:[8,9,10,3]}, {name:'周报',agent:'Claude Code',ids:[10,11]}, {name:'发布准备',agent:'Codex',ids:[4,6]}],
  windows: [
    {id:'c5',provider:'Codex',account:'个人账户',window:'5 小时窗口',percent:35,reset:[25,'16:25'],read:'14:28',tone:'warn',label:'余量偏低',full:[80,40]},
    {id:'c7',provider:'Codex',account:'个人账户',window:'7 天窗口',percent:68,reset:[29,'09:00'],read:'14:28',tone:'ok',label:'正常',full:[400,200]},
    {id:'cla',provider:'Claude',account:'工作账户',window:'5 小时窗口',percent:72,reset:[25,'18:00'],read:'14:25',tone:'ok',label:'正常',full:[30,30]},
    {id:'agyg',provider:'AGY',account:'工作账户',window:'Gemini 池 · 5 小时',percent:48,reset:[25,'14:20'],read:'14:18',tone:'neutral',label:'等待更新',full:[40,null],reasons:[null,'缺少价格']},
    {id:'agyc',provider:'AGY',account:'工作账户',window:'Claude/GPT 池 · 5 小时',percent:62,reset:null,read:'14:18',tone:'neutral',label:'样本不足',full:[null,null],reasons:['样本不足','样本不足']}
  ],
  segments: [[55,50,'13:25','本轮',3.80,1.90],[50,45,'13:42','本轮',4,2],[45,40,'14:04','本轮',4.20,2.10],[40,35,'14:28','本轮',4,null],[70,65,'10:05','上一轮',4,2],[65,60,'10:32','上一轮',null,2],[60,55,'10:41','上一轮',11.10,7.10,'波动过大']],
};
