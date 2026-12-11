/* Vehicle Bridge browser client: MQTT 3.1.1 over WSS, parser, and read-only UI. */
(function (root) {
  'use strict';
  var encoder = typeof TextEncoder !== 'undefined' ? new TextEncoder() : null;
  var decoder = typeof TextDecoder !== 'undefined' ? new TextDecoder() : null;
  function utf8(s) { if (encoder) return encoder.encode(String(s)); var out=[]; for(var i=0;i<String(s).length;i++){var c=String(s).charCodeAt(i); out.push(c<128?c:63)} return new Uint8Array(out); }
  function text(bytes) { if (decoder) return decoder.decode(bytes); var s=''; for(var i=0;i<bytes.length;i++) s+=String.fromCharCode(bytes[i]); return s; }
  function merge(a,b){for(var k in b)if(Object.prototype.hasOwnProperty.call(b,k))a[k]=b[k];return a;}
  function finite(v){ return typeof v==='number' && isFinite(v); }
  function number(v){ if(typeof v==='number'&&isFinite(v))return v; if(typeof v==='string'&&v.trim()!==''&&isFinite(Number(v)))return Number(v); return null; }
  function now(){return Date.now();}
  function parseJsonObject(s){ var value=JSON.parse(s); if(!value || Array.isArray(value) || typeof value!=='object') throw new Error('状态消息必须是 JSON 对象，不能是数组'); return value; }
  var LEGACY = {speed:'speedKph', bP:'socPct', bR:'batteryRangeKm', fP:'fuelPct', fR:'fuelRangeKm', tM:'totalMileageKm', hevM:'hevMileageKm', carType:'carType', bE:'batteryEnergy', fE:'fuelEnergy'};
  function normalizeObject(obj, fallbackVehicleId, legacyTimestamp, legacyName) {
    var isV1 = obj.schema === 'vehiclebridge/1';
    var metrics = {};
    var raw = obj.raw && typeof obj.raw==='object' && !Array.isArray(obj.raw) ? obj.raw : obj;
    if (isV1) {
      if (obj.metrics && typeof obj.metrics==='object' && !Array.isArray(obj.metrics)) metrics = merge({}, obj.metrics);
    } else {
      for(var old in LEGACY) if(Object.prototype.hasOwnProperty.call(obj, old)) metrics[LEGACY[old]]=obj[old];
      if (obj.metrics && typeof obj.metrics==='object' && !Array.isArray(obj.metrics)) metrics=merge(metrics,obj.metrics);
    }
    var ts=number(obj.timestamp); if(ts===null) ts=number(obj.DiFans); if(ts===null) ts=number(legacyTimestamp); var diagnostics=Array.isArray(obj.diagnostics)?obj.diagnostics.slice():[];
    if(ts===null){ts=now(); diagnostics.push('legacy timestamp fallback');}
    var id=String(obj.vehicleId || legacyName || fallbackVehicleId || 'UNKNOWN');
    var source=obj.source==='demo'?'demo':'byd';
    var seq=number(obj.sequence); if(seq===null)seq=0;
    return {schema:'vehiclebridge/1',vehicleId:id,timestamp:ts,sequence:seq,source:source,metrics:metrics,raw:raw,diagnostics:diagnostics,legacy:!isV1};
  }
  function parseMessage(input, fallbackVehicleId) {
    var str = (typeof input==='string' ? input : text(input instanceof Uint8Array ? input : new Uint8Array(input))).trim();
    if(!str) throw new Error('空状态消息');
    var legacyTs=null, name=null, obj=null;
    try { obj=parseJsonObject(str); return normalizeObject(obj,fallbackVehicleId,null,null); } catch(first) {
      if(str.charAt(0)==='[') throw new Error('状态消息必须是 JSON 对象，不能是数组');
      var start=str.indexOf('{'); if(start<0) throw new Error('未找到 JSON 对象：'+first.message);
      var lines=str.slice(0,start).split(/\r?\n/);
      for(var i=0;i<lines.length;i++) { var line=lines[i].trim(); if(/^DiFans\s*=\s*/i.test(line)) legacyTs=line.split('=').slice(1).join('=').trim(); else if(line) name=line; }
      try { obj=parseJsonObject(str.slice(start)); } catch(e){ throw new Error('旧格式 JSON 解析失败：'+e.message); }
      return normalizeObject(obj,fallbackVehicleId,legacyTs,name);
    }
  }
  function remainingLength(n){var a=[];do{var d=n%128;n=Math.floor(n/128);if(n>0)d|=128;a.push(d)}while(n>0);return new Uint8Array(a);}
  function variableString(s){var b=utf8(s),out=new Uint8Array(2+b.length);out[0]=(b.length>>8)&255;out[1]=b.length&255;out.set(b,2);return out;}
  function join(parts){var n=0;parts.forEach(function(p){n+=p.length});var out=new Uint8Array(n),o=0;parts.forEach(function(p){out.set(p,o);o+=p.length});return out;}
  function connectPacket(opts){var hasPassword=!!opts.password,hasUsername=!!opts.username||hasPassword;var vh=join([variableString('MQTT'),new Uint8Array([4,(hasUsername?128:0)|(hasPassword?64:0)|2]),new Uint8Array([0,60]),variableString(opts.clientId)]);if(hasUsername)vh=join([vh,variableString(opts.username||'')]);if(hasPassword)vh=join([vh,variableString(opts.password)]);return join([new Uint8Array([16]),remainingLength(vh.length),vh]);}
  function subscribePacket(topic,id){var body=join([new Uint8Array([(id>>8)&255,id&255]),variableString(topic),new Uint8Array([1])]);return join([new Uint8Array([130]),remainingLength(body.length),body]);}
  function pingPacket(){return new Uint8Array([192,0]);}
  function disconnectPacket(){return new Uint8Array([224,0]);}
  function readPackets(buffer,onPacket){
    var off=0;
    while(off+2<=buffer.length){
      var type=buffer[off]>>4,mul=1,rl=0,i=off+1,d,count=0;
      do{if(i>=buffer.length)return buffer.slice(off);d=buffer[i++];count++;if(count>4||(count===4&&(d&128)))throw new Error('MQTT 剩余长度异常');rl+=(d&127)*mul;mul*=128;}while(d&128);
      if(rl>1048576)throw new Error('MQTT 消息超过 1 MiB');
      if(i+rl>buffer.length)return buffer.slice(off);
      onPacket(type,buffer[off]&15,buffer.slice(i,i+rl));off=i+rl;
    }
    return buffer.slice(off);
  }
  function parsePublish(flags,body){
    if(body.length<2)throw new Error('PUBLISH 包过短');
    var n=(body[0]<<8)|body[1],p=2+n,qos=(flags>>1)&3,id=0;
    if(!n||body.length<p)throw new Error('PUBLISH topic 过短');
    if(qos>1)throw new Error('当前查看端只接受 QoS 0/1');
    if(qos===1){if(body.length<p+2)throw new Error('PUBLISH packet id 缺失');id=(body[p]<<8)|body[p+1];if(!id)throw new Error('PUBLISH packet id 为零');p+=2;}
    return {topic:text(body.slice(2,2+n)),payload:body.slice(p),qos:qos,packetId:id};
  }
  function MqttWssClient(opts){this.opts=opts;this.ws=null;this.buf=new Uint8Array(0);this.timer=null;this.onState=opts.onState||function(){};this.onPayload=opts.onPayload||function(){};this.onError=opts.onError||function(){};}
  MqttWssClient.prototype.connect=function(){
    this.close();var self=this;this.onState('connecting');
    try{
      var ws=new WebSocket(this.opts.url,['mqtt']);this.ws=ws;this.buf=new Uint8Array(0);ws.binaryType='arraybuffer';
      ws.onopen=function(){if(self.ws!==ws)return;try{ws.send(connectPacket(self.opts));}catch(e){self.fail(e.message);}};
      ws.onmessage=function(e){if(self.ws!==ws)return;try{if(typeof e.data==='string')throw new Error('Broker 返回文本而非 MQTT 二进制');self.buf=join([self.buf,new Uint8Array(e.data)]);self.buf=readPackets(self.buf,function(t,f,b){self.packet(t,f,b)});}catch(err){self.fail(err.message);}};
      ws.onerror=function(){if(self.ws===ws)self.fail('WebSocket 连接错误');};
      ws.onclose=function(e){if(self.ws!==ws)return;self.ws=null;self.stopPing();self.onState('closed',e&&e.reason?'连接关闭：'+e.reason:'连接已断开');};
    }catch(e){this.fail(e.message);}
  };
  MqttWssClient.prototype.packet=function(type,flags,body){
    var self=this;
    if(type===2){
      if(body.length!==2||body[1]!==0){this.fail('MQTT CONNACK 返回码：'+body[1]);return;}
      this.ws.send(subscribePacket(this.opts.topic,1));this.stopPing();
      this.timer=setInterval(function(){try{if(self.ws&&self.ws.readyState===1)self.ws.send(pingPacket());}catch(e){self.fail(e.message);}},25000);
    }else if(type===3){
      var p=parsePublish(flags,body);if(p.qos===1)this.ws.send(new Uint8Array([64,2,(p.packetId>>8)&255,p.packetId&255]));
      if(p.topic===this.opts.topic||this.opts.topic==='#')this.onPayload(p.payload,p.topic);
    }else if(type===9){
      if(body.length!==3||body[0]!==0||body[1]!==1||body[2]>1){this.fail('订阅被 broker 拒绝或返回异常');return;}
      this.onState('connected');
    }else if(type===13){/* PINGRESP */}
  };
  MqttWssClient.prototype.stopPing=function(){if(this.timer){clearInterval(this.timer);this.timer=null;}};
  MqttWssClient.prototype.fail=function(msg){this.close();this.onError(msg);this.onState('error',msg);};
  MqttWssClient.prototype.close=function(){this.stopPing();var ws=this.ws;this.ws=null;if(ws){try{if(ws.readyState===1)ws.send(disconnectPacket());}catch(e){}try{ws.close();}catch(e){}}this.onState('closed','已断开');};
  function demoState(id){return {schema:'vehiclebridge/1',vehicleId:id||'DEMO-001',timestamp:now(),sequence:1,source:'demo',metrics:{speedKph:42,socPct:78.5,batteryRangeKm:356,totalMileageKm:12840.6},raw:{demo:true,note:'local only'},diagnostics:['本地演示数据：未连接 broker']};}
  function esc(v){return String(v).replace(/[&<>"']/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c];});}
  var labels={speedKph:'速度',socPct:'电量',batteryRangeKm:'剩余续航',totalMileageKm:'总里程',fuelPct:'燃油比例',fuelRangeKm:'燃油续航',hevMileageKm:'混动里程',carType:'车型',batteryEnergy:'电池能量',fuelEnergy:'燃油能量'};
  function formatMetric(k,v){if(k==='socPct'||k==='fuelPct')return esc(v)+' %';if(k==='speedKph')return esc(v)+' km/h';if(/RangeKm|MileageKm/.test(k))return esc(v)+' km';return typeof v==='object'?esc(JSON.stringify(v)):esc(v);}
  function boot(){var $=function(id){return document.getElementById(id)}, broker=$('broker'),vehicle=$('vehicleId'),username=$('username'),password=$('password'),topic=$('topic'),status=$('status'),error=$('error'),source=$('source'),updated=$('updated'),sequence=$('sequence'),metrics=$('metrics'),details=$('details');var client=null;function setStatus(s,msg){status.className='status '+(s==='connected'?'ok':s==='connecting'?'busy':s==='error'?'bad':'idle');status.textContent=msg||({connected:'已连接并订阅',connecting:'连接中…',closed:'未连接',error:'连接错误'}[s]||s);}function show(state){source.textContent=state.source+(state.legacy?'（旧格式）':'');updated.textContent=new Date(state.timestamp).toLocaleString();sequence.textContent=state.sequence;var m=state.metrics||{},html='';Object.keys(m).forEach(function(k){html+='<article class="metric"><div class="label">'+esc(labels[k]||k)+'</div><div class="value">'+formatMetric(k,m[k])+'</div><div class="rawkey">'+esc(k)+'</div></article>';});metrics.innerHTML=html||'<div class="empty">消息没有可显示的 metrics。</div>';details.textContent=JSON.stringify({diagnostics:state.diagnostics,raw:state.raw},null,2);}function setTopic(){if(!topic.value.trim()&&vehicle.value.trim())topic.value='vehiclebridge/'+vehicle.value.trim()+'/state';}vehicle.addEventListener('input',function(){if(!topic.value||/^vehiclebridge\/[^/]+\/state$/.test(topic.value))setTopic();});$('connect').onclick=function(){error.textContent='';setTopic();if(!broker.value.trim()){error.textContent='请填写 WSS broker URL。';return;}if(!/^wss:\/\//i.test(broker.value.trim())){error.textContent='浏览器查看端只接受 wss:// URL。';return;}if(client)client.close();client=new MqttWssClient({url:broker.value.trim(),topic:topic.value.trim()||'vehiclebridge/'+vehicle.value.trim()+'/state',clientId:'vehicle-bridge-web-'+Math.random().toString(16).slice(2),username:username.value,password:password.value,onState:setStatus,onError:function(e){error.textContent=e;}});client.onPayload=function(bytes){try{show(parseMessage(bytes,vehicle.value.trim()));error.textContent='';}catch(e){error.textContent='状态解析错误：'+e.message;}};client.connect();};$('disconnect').onclick=function(){if(client){client.close();client=null;}setStatus('closed');};$('demo').onclick=function(){error.textContent='';show(demoState(vehicle.value.trim()));setStatus('closed','本地演示（未连接、未发布）');};setStatus('closed');}
  root.VehicleBridge={parseMessage:parseMessage,normalizeObject:normalizeObject,connectPacket:connectPacket,subscribePacket:subscribePacket,readPackets:readPackets,parsePublish:parsePublish,demoState:demoState,MqttWssClient:MqttWssClient};
  if(typeof document!=='undefined')document.addEventListener('DOMContentLoaded',boot);
})(typeof window!=='undefined'?window:globalThis);
