// Runs current browser planner commands in isolation; no browser state is changed.
// This is a regression baseline, not an end-to-end browser test.
const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const source = fs.readFileSync('web/app.js', 'utf8');
const palette = source.match(/^const ROUTE_PALETTE=.*$/m)[0];
const factory = source.match(/^function makeSegment.*$/m)[0];
const command = source.match(/^document.querySelector\('#new-segment'\).onclick=.*$/m)[0];
const endpoint = {id:'shared-end',order:2,name:'Junction',coordinates:[-120.18,38.93]};
const prior = {id:'segment-a',name:'Approach',color:'#ce5f32',points:[{id:'start',order:1,name:'Start',coordinates:[-120.19,38.92]},endpoint]};
const route = {id:'route-a',segments:[prior]};
const button = {};
const context = vm.createContext({crypto:require('node:crypto').webcrypto, document:{querySelector:()=>button},activeRoute:()=>route,
  activeSegmentId:prior.id,routePoints:prior.points,persistRoutes(){},renderSegments(){},renderWaypointList(){},syncWaypointMarkers(){},updateRoute(){}});
vm.runInContext([palette,factory,command].join('\n'),context);
button.onclick();
const next = route.segments[1];
const checks = [
  ['SEG-01 new segment shares previous endpoint identity',()=>assert.equal(next.points[0]?.id,endpoint.id)],
  ['SEG-02 shared endpoint retains coordinates and label',()=>assert.equal(JSON.stringify(next.points[0]),JSON.stringify(endpoint))],
  ['SEG-03 new segment selects a different preset color',()=>assert.notEqual(next.color,prior.color)],
  ['SEG-04 prior segment remains intact',()=>assert.equal(prior.points.length,2)]
];
let failures=0;
for(const [name,check] of checks){try{check();console.log(`PASS ${name}`)}catch{failures++;console.log(`FAIL ${name}`)}}
process.exitCode=failures?1:0;
