const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const source = fs.readFileSync(require('node:path').join(__dirname, '..', 'app.js'), 'utf8');
const context = { console, TextEncoder, TextDecoder, setInterval, clearInterval, Date, globalThis: {} };
vm.runInNewContext(source, context);
const api = context.globalThis.VehicleBridge;
assert(api, 'VehicleBridge export missing');

const v1 = api.parseMessage(JSON.stringify({schema:'vehiclebridge/1', vehicleId:'V-1', timestamp:1700000000000, sequence:7, source:'byd', metrics:{speedKph:23,socPct:88}, raw:{x:1}, diagnostics:[]}));
assert.equal(v1.vehicleId, 'V-1');
assert.equal(v1.metrics.speedKph, 23);
assert.equal(v1.source, 'byd');

const legacy = api.parseMessage('标题\nMy BYD\n{"speed":12,"bP":80,"bR":300,"bE":42,"fP":10,"fR":50,"fE":5,"tM":1234,"hevM":100,"carType":"DM-i","extra":[1,2]}');
assert.equal(legacy.legacy, true);
assert.equal(legacy.vehicleId, 'My BYD');
assert.equal(legacy.timestamp > 0, true);
assert.deepEqual(JSON.parse(JSON.stringify(legacy.metrics)), {speedKph:12,socPct:80,batteryRangeKm:300,batteryEnergy:42,fuelPct:10,fuelRangeKm:50,fuelEnergy:5,totalMileageKm:1234,hevMileageKm:100,carType:'DM-i'});
assert.deepEqual(Array.from(legacy.raw.extra), [1,2]);

const withDiFans = api.parseMessage('标题\nDiFans=1700000000123\n{"speed":2}');
assert.equal(withDiFans.timestamp, 1700000000123);
assert.equal(withDiFans.vehicleId, '标题');
assert.throws(() => api.parseMessage('[1,2]'), /对象|数组/);
assert.throws(() => api.parseMessage('nothing'), /未找到/);

const bytes = api.connectPacket({clientId:'test', username:'u', password:'p'});
assert.equal(bytes[0], 0x10);
assert.equal(bytes[1] > 0, true);
const sub = api.subscribePacket('vehiclebridge/V-1/state', 1);
assert.equal(sub[0], 0x82);
let packets = [];
const connack = new Uint8Array([0x20,2,0,0]);
const publishBody = new Uint8Array([0,3,0x61,0x2f,0x62,123,125]);
const publish = new Uint8Array([0x30,publishBody.length,...publishBody]);
const all = new Uint8Array([...connack, ...publish]);
const rest = api.readPackets(all, (type, flags, body) => packets.push({type, flags, body:Array.from(body)}));
assert.equal(rest.length, 0);
assert.deepEqual(packets.map(p => p.type), [2,3]);
assert.equal(api.parseMessage('{"DiFans":1700000000456,"speed":2}').timestamp,1700000000456);
assert.throws(() => api.parseMessage('[{"speed":2}]'), /对象|数组/);
const passwordOnly=api.connectPacket({clientId:'test',password:'p'});
assert.equal(passwordOnly[9],0xc2);
assert.throws(() => api.readPackets(new Uint8Array([0x30,0xff,0xff,0xff,0xff,0]),()=>{}), /长度/);
const fragmented=all.slice(0,5);
assert.equal(api.readPackets(fragmented,()=>{}).length,1);
const instances=[];
class FakeSocket {
  constructor(){this.readyState=1;this.sent=[];instances.push(this);}
  send(bytes){this.sent.push(Array.from(bytes));}
  close(){this.readyState=3;}
}
context.WebSocket=FakeSocket;
let state='',received=0,error='';
const client=new api.MqttWssClient({url:'wss://example.invalid/mqtt',topic:'a/b',clientId:'test',onState:s=>{state=s;},onError:e=>{error=e;},onPayload:()=>{received++;}});
client.connect();
const socket=instances[0];
socket.onopen();
function deliver(bytes){socket.onmessage({data:new Uint8Array(bytes).buffer});}
deliver([0x20,2,0,0]);
assert.equal(socket.sent[1][0],0x82);
deliver([0x90,3,0,1,1]);
assert.equal(state,'connected');
deliver([0x32,9,0,3,97,47,98,0,7,123,125]);
assert.equal(received,1);
assert.deepEqual(socket.sent[socket.sent.length-1],[0x40,2,0,7]);
deliver([0x32,5,0,3,97,47,98]);
assert.match(error,/packet id/);
assert.equal(state,'error');
client.close();
console.log('web-viewer tests: PASS (v1, legacy, DiFans, arrays, framing, QoS 1 PUBACK, protocol errors)');
