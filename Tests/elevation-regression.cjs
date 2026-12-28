const {test} = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const core = require('../web/src/services/elevation.js');
const source = fs.readFileSync('web/app.js','utf8');
const samples = [{distance:0,elevation:100,coordinate:[-120,38]},{distance:1000,elevation:200,coordinate:[-119.9,38.1]}];
const first = {id:'a',distance:1,color:'orange',profile:{samples}};
const second = {id:'b',distance:1,color:'blue',profile:{samples:samples.map(p=>({...p,coordinate:[p.coordinate[0]+1,p.coordinate[1]+1]}))}};
const route = {id:'r',name:'Route',segments:[first,second]};
test('hover excludes negative/beyond-profile distances and NoData',()=>{
  assert.equal(core.sampleAtDistance(samples,-1),null);
  assert.equal(core.sampleAtDistance(samples,1001),null);
  assert.equal(core.sampleAtDistance([samples[0],{...samples[1],elevation:null}],500),null);
});
test('hover selects one segment at cumulative distance, including shared boundary',()=>{
  assert.equal(core.profileHit(route,500).segment.id,'a');
  assert.equal(core.profileHit(route,1500).segment.id,'b');
  assert.equal(core.profileHit(route,1000).segment.id,'b');
  assert.equal(core.profileHit(route,2000).segment.id,'b');
  assert.equal(core.profileHit(route,2001),null);
  assert.equal(core.profileHit({...route,segments:[{...first,hidden:true},second]},500),null);
  assert.equal(core.profileHit({...route,segments:[{...first,hidden:true},second]},1500).offset,1000);
});
test('map position interpolates smoothly along segment two',()=>{
  const hit=core.profileHit(route,1500);
  assert.ok(Math.abs(hit.sample.coordinate[0]+118.95)<1e-9);
  assert.ok(Math.abs(hit.sample.coordinate[1]-39.05)<1e-9);
});
test('canvas integration draws exactly one hover dot and moves marker beyond selected segment',()=>{
  let dots=0,markerCoordinate=null,markerRemoved=false;
  const ctx=new Proxy({arc(){dots++}},{get:(obj,key)=>obj[key]||(()=>{})});
  const readout={childNodes:[],replaceChildren(){this.childNodes=[]},append(x){this.childNodes.push(x)},prepend(x){this.childNodes.unshift(x)}};
  const canvas={clientWidth:400,clientHeight:132,getContext:()=>ctx};
  const context=vm.createContext({TrailElevation:core,document:{querySelector:id=>id==='#profile'?canvas:readout,createElement:()=>({})},window:{devicePixelRatio:1},unitSystem:"imperial",routes:[route,{...route,id:"other",name:"Other route"}],activeRoute:()=>route,activeRouteId:'r',activeSegmentId:'a',profileHoverDistance:1500,profileCursorMarker:null,sampleAtDistance:core.sampleAtDistance,formatDistance:String,formatElevation:String,routeLength:()=>0,map:{},maplibregl:{Marker:class{setLngLat(p){markerCoordinate=p;return this}addTo(){return this}remove(){markerRemoved=true}}}});
  const draw=source.slice(source.indexOf('function drawProfile() {'),source.indexOf("window.addEventListener('resize'"));
  vm.runInContext(draw+'\ndrawProfile();',context);
  assert.equal(dots,1); assert.equal(readout.childNodes.length,2); assert.ok(markerCoordinate);assert.equal(markerRemoved,false);
  context.profileHoverDistance=null;vm.runInContext('drawProfile()',context);assert.equal(markerRemoved,true);
});
test('canvas profile draws visible elevation from every segment at cumulative distance',()=>{
  const strokes=[];let strokeStyle='';
  const ctx=new Proxy({stroke(){strokes.push(strokeStyle)}},{get:(obj,key)=>key==='strokeStyle'?strokeStyle:(obj[key]||(()=>{})),set:(obj,key,value)=>{if(key==='strokeStyle')strokeStyle=value;else obj[key]=value;return true}});
  const canvas={clientWidth:400,clientHeight:132,getContext:()=>ctx};
  const context=vm.createContext({TrailElevation:core,document:{querySelector:id=>id==='#profile'?canvas:{replaceChildren(){},append(){},prepend(){}},createElement:()=>({})},window:{devicePixelRatio:1},unitSystem:'imperial',routes:[route],activeRoute:()=>route,activeRouteId:'r',activeSegmentId:'a',profileHoverDistance:null,profileCursorMarker:null,sampleAtDistance:core.sampleAtDistance,formatDistance:String,formatElevation:String,routeLength:()=>0,map:{},maplibregl:{Marker:class{}}});
  const draw=source.slice(source.indexOf('function drawProfile() {'),source.indexOf("window.addEventListener('resize'"));
  vm.runInContext(draw+'\ndrawProfile();',context);
  assert.ok(strokes.includes('orange'),'first segment color is plotted');
  assert.ok(strokes.includes('blue'),'later segment color is plotted');
  assert.ok(strokes.filter(color=>color==='orange'||color==='blue').length>=2,'each segment has its own profile stroke');
});
test('segment deletion removes only the selected segment and retains remaining order',()=>{
  const helper=source.slice(source.indexOf('function removeSegmentFromRoute('),source.indexOf('function deleteSegment('));
  const context=vm.createContext({});
  vm.runInContext(helper,context);
  const route={segments:[{id:'a'},{id:'b'},{id:'c'}]};
  const result=vm.runInContext("removeSegmentFromRoute(route,'b')",Object.assign(context,{route}));
  assert.equal(result.removed.id,'b');
  assert.equal(result.activeId,'c');
  assert.deepEqual(route.segments.map(segment=>segment.id),['a','c']);
});
test('deleting the last segment leaves caller a replacement slot',()=>{
  const helper=source.slice(source.indexOf('function removeSegmentFromRoute('),source.indexOf('function deleteSegment('));
  const context=vm.createContext({route:{segments:[{id:'only'}]}});
  vm.runInContext(helper,context);
  const result=vm.runInContext("removeSegmentFromRoute(route,'only')",context);
  assert.equal(result.activeId,null);
  assert.equal(context.route.segments.length,0);
});
test('empty later segment restores the preceding endpoint as its routing start',()=>{
  const helper=source.slice(source.indexOf('function restoreSegmentJunction('),source.indexOf('function deleteRoutePoint('));
  const junction={id:'junction',order:4,name:'Ridge junction',coordinates:[-120.2,38.9]};
  const route={segments:[{points:[{id:'start'},junction]},{points:[]}]};
  const context=vm.createContext({route,segment:route.segments[1]});
  vm.runInContext(helper+'restoreSegmentJunction(route,segment)',context);
  assert.equal(route.segments[1].points.length,1);
  assert.equal(route.segments[1].points[0].id,'junction');
  assert.equal(JSON.stringify(route.segments[1].points[0].coordinates),JSON.stringify([-120.2,38.9]));
  assert.equal(route.segments[0].points.length,2,'previous segment stays intact');
});
test('persistent coordinate cache reuses overlapping profiles without re-fetching',async()=>{
  let count=0;
  const cache=new Map();
  const fetch=async points=>{count+=points.length;return points.map(p=>({...p,elevation:123}))};
  const sampler=core.createSampler(fetch,{cache});
  await sampler(samples); await sampler([...samples,{distance:1100,coordinate:[-119.8,38.2]}]);
  assert.equal(count,3);
  const restored=core.createSampler(fetch,{cache:new Map(JSON.parse(JSON.stringify([...cache])))});
  await restored(samples);assert.equal(count,3);
});
test('concurrent identical samples share requests and retain caller-local chainage',async()=>{
  let calls=0;
  const sampler=core.createSampler(async points=>{calls++;await new Promise(r=>setTimeout(r,5));return points.map(p=>({...p,elevation:100}))});
  const [a,b]=await Promise.all([sampler(samples),sampler(samples.map(p=>({...p,distance:p.distance+99})))]);
  assert.equal(calls,1);assert.equal(a[0].distance,0);assert.equal(b[0].distance,99);
});
test('requests use bounded concurrent small batches',async()=>{
  let active=0,peak=0,calls=0;
  const sampler=core.createSampler(async points=>{calls++;active++;peak=Math.max(peak,active);assert.ok(points.length<=40);await new Promise(r=>setTimeout(r,5));active--;return points.map(p=>({...p,elevation:100}))});
  const points=Array.from({length:180},(_,i)=>({distance:i,coordinate:[-120+i/10000,38]}));
  await sampler(points);assert.equal(calls,5);assert.equal(peak,3);
});
test('failed and NoData requests remain retryable',async()=>{
  let calls=0;
  const sampler=core.createSampler(async points=>{calls++;if(calls===1)throw Error('offline');return points.map(p=>({...p,elevation:calls===2?null:100}))});
  await assert.rejects(sampler(samples));await new Promise(r=>setImmediate(r));
  await sampler(samples);await new Promise(r=>setImmediate(r));await sampler(samples);assert.equal(calls,3);
});
// Exercise the actual application scheduler with controlled responses and timers.
function schedulerFixture(){
  const segment={distance:1,legs:[{coordinates:[[-120,38],[-119.99,38]]}]},r={segments:[segment]};
  const jobs=new Map();let timerID=0,requests=0,resolveRequest;
  const c=vm.createContext({TrailElevation:core,routes:[r],elevationTimers:new WeakMap(),elevationRequests:new Map(),elevationCache:new Map(),localStorage:{setItem(){}},setTimeout:job=>{jobs.set(++timerID,job);return timerID},clearTimeout:id=>jobs.delete(id),routeLength:()=>1,routeSamplePoints:()=>[],cachedRouteSamples:()=>{requests++;return new Promise(resolve=>resolveRequest=resolve)},persistRoutes(){},renderRouteStats(){},console});
  for(const [start,end] of [['function coordinateSampleAtDistance(', 'function summarizeElevation('],['function summarizeElevation(', 'const elevationTimers'],['function requestElevation(', 'function profileStatus(']])vm.runInContext(source.slice(source.indexOf(start),source.indexOf(end,source.indexOf(start))),c);
  c.r=r;c.segment=segment;
  return {c,jobs,get requests(){return requests},resolve:()=>resolveRequest([{distance:0,elevation:100,coordinate:[-120,38]}])};
}
test('repeated identical request does not cancel the scheduled elevation job',async()=>{
  const f=schedulerFixture();vm.runInContext('requestElevation(r,segment);requestElevation(r,segment)',f.c);
  assert.equal(f.jobs.size,1);[...f.jobs.values()][0]();assert.equal(f.requests,1);f.resolve();await new Promise(r=>setImmediate(r));
  assert.equal(f.c.segment.profile.status,'ready');
});
test('late elevation result cannot replace edited geometry profile',async()=>{
  const f=schedulerFixture();vm.runInContext('requestElevation(r,segment)',f.c);[...f.jobs.values()][0]();
  f.c.segment.profile={key:'newer',status:'loading'};f.resolve();await new Promise(r=>setImmediate(r));assert.equal(f.c.segment.profile.key,'newer');
});

test('trailing empty segment does not hide the route endpoint cursor',()=>{
  assert.equal(core.profileHit({...route,segments:[first,second,{id:'empty',distance:0}]},2000).segment.id,'b');
});
test('rapid edits debounce earlier elevation jobs before a network request',()=>{
  const f=schedulerFixture();vm.runInContext('requestElevation(r,segment)',f.c);
  f.c.segment.legs=[{coordinates:[[-120,38],[-119.98,38]]}];
  vm.runInContext('requestElevation(r,segment)',f.c);
  assert.equal(f.jobs.size,1);assert.equal(f.requests,0);
});

test('legacy restore leaves missing later profiles eligible for sampling', () => {
  const code = source.slice(source.indexOf('function restoreSavedElevation('), source.indexOf('function restoreRoutes('));
  const context = vm.createContext({validCoordinate: Array.isArray, summarizeElevation: () => ({gain: 1, loss: 0})});
  vm.runInContext(code, context);
  for (const heights of [[], [null,null], [100,null]]) {
    const segment = {id:'later'};
    context.segment = segment;
    context.data = {samples: heights.map((elevationMeters, i) => ({elevationMeters, distanceMeters: i*25}))};
    vm.runInContext('restoreSavedElevation(segment,data)', context);
    assert.equal(segment.profile, undefined);
  }
  context.data = {samples:[{distanceMeters:0,elevationMeters:100},{distanceMeters:25,elevationMeters:101}]};
  vm.runInContext('restoreSavedElevation(segment,data)', context);
  assert.equal(context.segment.profile.status, 'ready');
});
