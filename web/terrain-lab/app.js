/* TrailMap Terrain Lab fork: experimental hillshade and 3D preview. */
const labQuery = new URLSearchParams(location.search);
const labCompareMode = labQuery.get('compare') === '1'
  && window.parent !== window && location.origin !== 'null';
if (labCompareMode) document.body.classList.add('lab-compare-embed');
const washingtonComparisonRequest = labCompareMode && labQuery.get('washington') === '1'
  ? fetch('/api/v1/terrain-lab/washington').then(response => response.ok ? response.json() : null).catch(() => null)
  : null;
const regions = [
  {id:'tahoe',name:'Tahoe / Desolation',detail:'Sierra Nevada · Forest & Wilderness',icon:'◈',center:[-120.18,38.93],zoom:11.4,bbox:[38.71,-120.455,39.15,-119.915]},
  {id:'glacier',name:'Glacier National Park',detail:'Montana · National Park',icon:'❄️',center:[-113.44,48.75],zoom:10.2,bbox:[48.40,-114.25,49.02,-113.12]},
  {id:'santa-cruz',name:'Santa Cruz Mountains Redwoods',detail:'California · Dense forest stress case',icon:'◈',center:[-122.15,37.15],zoom:10.5,bbox:[36.964,-122.406,37.328,-121.978]},
  {id:'yosemite',name:'Yosemite National Park',detail:'California · National Park',icon:'◈',center:[-119.54,37.79],zoom:10.5,bbox:[37.29,-119.99,38.29,-119.09]}
];
// Advertised coverage footprints per the map architecture coverage contract
// (Plans/TrailMap-Map-Architecture-and-Label-Handoff.md §Coverage contract):
// [west, south, east, north] rectangles that every layer must share. Mirrors
// web/coverage-fixtures.json — keep both in sync when footprints change.
const COVERAGE_FOOTPRINTS={
  tahoe:[-120.455,38.710,-119.915,39.150],
  glacier:[-114.25,48.40,-113.12,49.02],
  'santa-cruz':[-122.406,36.964,-121.978,37.328],
  yosemite:[-119.99,37.29,-119.09,38.29]
};
function footprintRing([west,south,east,north]){
  // Counterclockwise rectangle; reverse it when used as a hole.
  return [[west,south],[east,south],[east,north],[west,north],[west,south]];
}
function coverageOutlineGeoJSON(){
  return {type:'FeatureCollection',features:Object.entries(COVERAGE_FOOTPRINTS).map(([region,bounds])=>({
    type:'Feature',properties:{region},geometry:{type:'Polygon',coordinates:[footprintRing(bounds)]}}))};
}
function inverseFootprintGeoJSON(footprints){
  const world=[[-179.9,-85],[179.9,-85],[179.9,85],[-179.9,85],[-179.9,-85]];
  const holes=footprints.map(bounds=>footprintRing(bounds).reverse());
  return {type:'Feature',properties:{},geometry:{type:'Polygon',coordinates:[world,...holes]}};
}
function coverageOutsideGeoJSON(){
  return inverseFootprintGeoJSON(Object.values(COVERAGE_FOOTPRINTS));
}
function inversePackFootprint(footprint) {
  const world = footprintRing([-179.9, -85, 179.9, 85]);
  const polygons = footprint.type === 'Polygon' ? [footprint.coordinates] : footprint.coordinates;
  function orient(ring, counterclockwise) {
    const area = ring.slice(1).reduce((sum, [x, y], i) => sum + ring[i][0] * y - x * ring[i][1], 0);
    return (area > 0) === counterclockwise ? ring : [...ring].reverse();
  }
  const outside = [world, ...polygons.map(([outer]) => orient(outer, false))];
  const holes = polygons.flatMap(polygon => polygon.slice(1).map(ring => [orient(ring, true)]));
  return {type:'Feature', properties:{}, geometry:{type:'MultiPolygon', coordinates:[outside, ...holes]}};
}
function ensureCoverageLayers(){
  if(map.getSource('coverage-outline'))return;
  map.addSource('coverage-outline',{type:'geojson',data:coverageOutlineGeoJSON()});
  map.addSource('coverage-outside',{type:'geojson',data:coverageOutsideGeoJSON()});
  // Dim the background outside the advertised footprints.
  map.addLayer({id:'coverage-outside-dim',type:'fill',source:'coverage-outside',
    paint:{'fill-color':'#101318','fill-opacity':.38}});
  // Thin dashed outline at the exact footprint rectangle, one per region.
  map.addLayer({id:'coverage-outline-line',type:'line',source:'coverage-outline',
    paint:{'line-color':'#e8e4d8','line-width':1,'line-dasharray':[3,2.4],
      'line-opacity':['interpolate',['linear'],['zoom'],5,.35,9,.55]}});
}
let pmtilesProtocol=null;
// Mixes a flat hex color toward white by `fraction`, preserving hue so
// per-class label distinctions (water, roads, places, trails) survive a
// uniform brightness lift. Non-hex input passes through untouched.
function liftHexColor(color, fraction) {
  if (typeof color !== 'string' || !/^#[0-9a-fA-F]{6}$/.test(color)) return color;
  const channel = i => {
    const value = parseInt(color.slice(1 + i * 2, 3 + i * 2), 16);
    return Math.round(value + (255 - value) * fraction);
  };
  return `#${[0, 1, 2].map(i => channel(i).toString(16).padStart(2, '0')).join('')}`;
}

const compareLabelMinZooms = new Map();
const compareLabelPaint = new Map();
if(window.pmtiles&&window.maplibregl?.addProtocol){
  // Metadata mode copies vector_layers into MapLibre sources. The optional
  // boundary layer is feature-detected from that metadata; without it the
  // asynchronous orientation-boundary activation can never fire.
  pmtilesProtocol=new pmtiles.Protocol({metadata:true});
  const pmtilesTile=pmtilesProtocol.tile;
  maplibregl.addProtocol('pmtiles',(params,abortController)=>Promise.resolve(pmtilesTile(params,abortController)).then(response=>{
    // pmtiles returns null data for an absent raster tile. MapLibre treats that
    // result as permanently loading; reject it instead so a clipped terrain
    // archive can finish rendering with the missing edge tile simply absent.
    if(response?.data===null)throw new Error('PMTiles raster tile is absent from the archive');
    return response;
  }));
}
const map=new maplibregl.Map({container:'map',style:{version:8,glyphs:new URL('../fonts/',location.href).href+'{fontstack}/{range}.pbf',sources:{},layers:[{id:'empty-background',type:'background',paint:{'background-color':'#20242a'}}],transition:{duration:350,delay:0}},center:regions[0].center,zoom:regions[0].zoom,pitch:0,maxPitch:labCompareMode?TrailMapAB.LIMITS.maxPitch:0,trackResize:!labCompareMode,dragRotate:false,touchPitch:false,hash:false,attributionControl:true});
map.addControl(new maplibregl.NavigationControl({showCompass:false,showZoom:false}),'top-right');
map.touchZoomRotate.disableRotation();
if (!labCompareMode) map.doubleClickZoom.disable();
const LAB_TERRAIN = {
  tahoe: {source: 'tahoe-terrain', hillshade: 'tahoe-hillshade', fadeFrom: 13, fadeTo: 16},
  glacier: {source: 'glacier-terrain', hillshade: 'glacier-hillshade', fadeFrom: 12, fadeTo: 15},
  'santa-cruz': {source: 'santa-cruz-terrain', hillshade: 'santa-cruz-hillshade', fadeFrom: 12, fadeTo: 15},
  yosemite: {source: 'yosemite-terrain', hillshade: 'yosemite-hillshade', fadeFrom: 12, fadeTo: 15}
};
const labFadeToggle = document.querySelector('#terrain-fade-toggle');
const lab3DToggle = document.querySelector('#terrain-3d-toggle');
const labPitchControl = document.querySelector('#terrain-pitch-control');
const labPitch = document.querySelector('#terrain-pitch');
const labMaxPitch = Number(labPitch.max);

const labReliefStyle = document.querySelector('#terrain-relief-style');
let compareHillshadeIntensity = null;
let compareHillshadeHighlight;
let compareHillshadeShadow;
let compareArtifactSet;
function regionalArtifactURL(file) {
  const prefix = labCompareMode && compareArtifactSet === 'candidate' ? 'compare-pack' : 'pack';
  return `pmtiles://${location.origin}/${prefix}/${file}`;
}
function applyLabHillshade() {
  const mitigate = labFadeToggle.checked;
  const style = labReliefStyle.value;
  labReliefStyle.disabled = !mitigate;
  for (const {hillshade, fadeFrom, fadeTo} of Object.values(LAB_TERRAIN)) {
    if (!map.getLayer(hillshade)) continue;
    const ramp = (end, a, b) => ['interpolate', ['linear'], ['zoom'], fadeFrom, a, end, b];
    const intensity = !mitigate ? 0.45 : style === 'contours'
      ? ramp(fadeFrom + 2, 0.45, 0) : ramp(fadeTo, 0.45, style === 'soft' ? 0.20 : 0.07);
    const highlight = mitigate && style === 'soft' ? ramp(fadeTo, '#f4efe4', '#898780') : '#f4efe4';
    map.setPaintProperty(hillshade, 'hillshade-exaggeration', compareHillshadeIntensity ?? intensity);
    map.setPaintProperty(hillshade, 'hillshade-highlight-color', compareHillshadeHighlight === 'muted' ? '#b1aa9c' : highlight);
    if (labCompareMode) map.setPaintProperty(hillshade, 'hillshade-shadow-color', compareHillshadeShadow === 'lifted' ? '#343b42' : '#1c2126');
  }
}

function exitLab3D() {
  lab3DToggle.checked = false;
  labPitchControl.hidden = true;
  map.dragRotate.disable();
  map.touchZoomRotate.disableRotation();
  const terrain = map.getTerrain();
  if (!terrain) return;
  map.stop();
  map.touchPitch.disable();
  map.setTerrain(null);
  routeMarkers.forEach(marker => marker.setDraggable(true));
  map.removeSource(terrain.source);
  if (!labCompareMode) {
    map.jumpTo({pitch: 0});
    map.setMaxPitch(0);
  }
}

function syncLab3DAvailability() {
  const source = LAB_TERRAIN[selectedRegion?.id]?.source;
  lab3DToggle.disabled = !source || !map.getSource(source);
}

labFadeToggle.onchange = applyLabHillshade;
labReliefStyle.onchange = applyLabHillshade;
lab3DToggle.onchange = () => {
  const source = LAB_TERRAIN[selectedRegion?.id]?.source;
  if (!lab3DToggle.checked || !source || !map.getSource(source)
      || !document.querySelector('#print-overlay').classList.contains('hidden')) {
    exitLab3D();
    return;
  }
  setPlacement(null);
  setProbe(false);
  map.stop();
  // Give the mesh its own tile cache without duplicating the offline archive.
  const meshSource = `${source}-mesh`;
  map.addSource(meshSource, map.getStyle().sources[source]);
  map.setMaxPitch(labMaxPitch);
  map.setTerrain({source: meshSource, exaggeration: 1});
  routeMarkers.forEach(marker => marker.setDraggable(false));
  map.touchPitch.enable();
  map.dragRotate.enable();
  map.touchZoomRotate.enableRotation();
  labPitchControl.hidden = false;
  if (!labCompareMode) map.jumpTo({pitch: 45});
};
labPitch.oninput = () => { if (map.getTerrain()) map.setPitch(Number(labPitch.value)); };
map.on('pitch', () => { labPitch.value = String(Math.round(map.getPitch())); });
const ROUTE_PALETTE=[{name:'Trail orange',color:'#ce5f32'},{name:'River blue',color:'#4387d1'},{name:'Lake teal',color:'#30afa3'},{name:'Pine green',color:'#76b947'},{name:'Wildflower',color:'#ab72d5'},{name:'Sun gold',color:'#e3b341'},{name:'Berry',color:'#e75d78'}];
const LEGACY_ROUTE_COLORS={'#d98b3a':'#e3b341','#ad5d44':'#ce5f32','#c29a4b':'#e3b341','#a95255':'#e75d78','#83714b':'#76b947'};
function routeColorFromData(color,fallback){const normalized=String(color||'').toLowerCase();return ROUTE_PALETTE.find(option=>option.color===normalized)?.color||LEGACY_ROUTE_COLORS[normalized]||fallback}
function makeSegment(name='Segment 1',color=null){return{id:crypto.randomUUID(),name,color:color||ROUTE_PALETTE[0].color,points:[],hidden:false,network:[],direct:[],draftLegModes:{}}}
function makeRoute(name='Route 1'){const used=new Set(routes.flatMap(route=>route.segments.map(segment=>segment.color))),available=ROUTE_PALETTE.find(option=>!used.has(option.color));if(!available)return null;const segment=makeSegment('Segment 1',available.color);return{id:crypto.randomUUID(),name,segments:[segment],activeSegmentId:segment.id,network:[],direct:[],pins:[]}}
function pointFromData(p){const color=routeColorFromData(p.color,null),point={id:p.id||crypto.randomUUID(),order:Number.isInteger(p.order)?p.order:null,name:String(p.name||'Point'),coordinates:p.coordinates.map(Number)};if(color)point.color=color;return point}
function normalizeRoutingMode(mode){return mode==='line'?'line':'magnet'}
function legKey(from,to){return `${from.id}->${to.id}`}
function copyLegCoordinates(coordinates){return coordinates.map(coordinate=>[...coordinate])}
function restoreSavedElevation(segment, elevation) {
  if (!Array.isArray(elevation?.samples)) return;
  const samples = elevation.samples.filter(sample => Number.isFinite(sample?.distanceMeters) && sample.distanceMeters >= 0)
    .map(sample => ({distance: sample.distanceMeters,
      elevation: Number.isFinite(sample.elevationMeters) ? sample.elevationMeters : null,
      coordinate: validCoordinate(sample.coordinates) ? sample.coordinates : null,
      legIndex: Number.isInteger(sample.legIndex) ? sample.legIndex : null}));
  const drawable = samples.some((sample, i) => i && Number.isFinite(sample.elevation)
    && Number.isFinite(samples[i-1].elevation) && sample.distance > samples[i-1].distance);
  if (!drawable || samples.some((sample, i) => i && sample.distance <= samples[i-1].distance)) return;
  segment.profile = {key: `saved:${segment.id}`, samples, stats: summarizeElevation(samples), status: 'ready'};
}
function restoreRoutes(){
  // Point ids are globally independent in the lab. Keep the first occurrence and
  // copy later occurrences so editing one route can never move another route.
  const usedPointIds=new Set();
  try{
    const saved=JSON.parse(localStorage.getItem('trailmap.terrainLab.routes')||'[]');
    if(!Array.isArray(saved))return[];
    return saved.filter(r=>r&&(Array.isArray(r.points)||Array.isArray(r.segments))).map((r,i)=>{
      const fallbackColor=ROUTE_PALETTE[i%ROUTE_PALETTE.length].color;
      const sourceSegments=Array.isArray(r.segments)&&r.segments.length?r.segments:[{
        name:'Segment 1',color:r.color,points:Array.isArray(r.points)?r.points:[],legs:r.legs,geometry:r.geometry,elevation:r.elevation,draftLegModes:r.draftLegModes
      }];
      const firstSource=sourceSegments[0]||{};
      const baseColor=routeColorFromData(firstSource.color??r.color,fallbackColor);
      const segment={
        ...makeSegment('Segment 1',baseColor),
        id:firstSource.id||crypto.randomUUID(),
        hidden:false,
        points:[],
        draftLegModes:{},
        geometry:[],
        savedLegs:undefined,
        savedElevation:sourceSegments.length===1?firstSource.elevation:undefined
      };
      const aliases=new Map(),flattenedLegs=[];
      let lastSourceId=null;
      function remapDraftModes(source){
        if(!source?.draftLegModes||typeof source.draftLegModes!=='object')return;
        for(const [key,value] of Object.entries(source.draftLegModes)){
          const parts=key.split('->');
          if(parts.length!==2)continue;
          const from=aliases.get(parts[0]),to=aliases.get(parts[1]);
          if(from&&to&&from!==to)segment.draftLegModes[`${from}->${to}`]=normalizeRoutingMode(value);
        }
      }
      sourceSegments.forEach((source)=>{
        const sourceColor=routeColorFromData(source?.color,baseColor);
        const sourcePoints=(Array.isArray(source?.points)?source.points:[]).filter(p=>Array.isArray(p?.coordinates)&&p.coordinates.length===2);
        sourcePoints.forEach((p,pointIndex)=>{
          const originalId=String(p.id||crypto.randomUUID());
          const numericCoordinates=p.coordinates.map(Number);
          const previous=segment.points.at(-1);
          // Old multi-segment drafts duplicated the junction control point. Keep the
          // incoming copy so flattening never creates a zero-length leg.
          const collapse=pointIndex===0&&previous&&(lastSourceId===originalId||sameCoordinate(previous.coordinates,numericCoordinates));
          if(collapse){
            aliases.set(originalId,previous.id);
            lastSourceId=originalId;
            return;
          }
          let id=originalId;
          if(usedPointIds.has(id))id=crypto.randomUUID();
          usedPointIds.add(id);
          aliases.set(originalId,id);
          const copied=pointFromData({...p,id,coordinates:numericCoordinates});
          copied.coordinates=[...copied.coordinates];
          copied.color=routeColorFromData(p.color,null)||sourceColor;
          segment.points.push(copied);
          lastSourceId=originalId;
        });
        remapDraftModes(source);
        const restoredLegs=restoreRouteLegs(source?.legs);
        if(restoredLegs)flattenedLegs.push(...restoredLegs);
      });
      const legCount=Math.max(0,segment.points.length-1);
      if(flattenedLegs.length===legCount)segment.savedLegs=flattenedLegs;
      else if(sourceSegments.length===1&&Array.isArray(firstSource.geometry)){
        const geometry=firstSource.geometry.filter(validCoordinate).map(coordinate=>[...coordinate]);
        if(geometry.length>1)segment.savedLegs=[{type:'network',coordinates:geometry,routingMode:'magnet'}];
      }
      const savedLegsAlign=flattenedLegs.length===legCount;
      segment.points.slice(1).forEach((point,index)=>{
        const key=legKey(segment.points[index],point),mode=savedLegsAlign?flattenedLegs[index]?.routingMode:null;
        if(!segment.draftLegModes[key]&&(mode==='line'||mode==='magnet'))segment.draftLegModes[key]=normalizeRoutingMode(mode);
      });
      if(sourceSegments.length===1)restoreSavedElevation(segment,firstSource.elevation);
      return{id:r.id||crypto.randomUUID(),name:String(r.name||`Route ${i+1}`),segments:[segment],activeSegmentId:segment.id,pins:Array.isArray(r.pins)?r.pins:[],network:[],direct:[]};
    });
  }catch{return[]}
}
let routes=restoreRoutes();if(!routes.length)routes=[makeRoute()];let nextPointOrder=1;const orderByPointId=new Map();for(const route of routes)for(const point of route.segments.flatMap(s=>s.points)){if(orderByPointId.has(point.id))point.order=orderByPointId.get(point.id);else{point.order=Number.isInteger(point.order)&&point.order>0?point.order:nextPointOrder;orderByPointId.set(point.id,point.order)}nextPointOrder=Math.max(nextPointOrder,point.order+1)}let savedActiveRoute=null;try{savedActiveRoute=localStorage.getItem('trailmap.terrainLab.activeRoute')}catch{}let activeRouteId=routes.some(r=>r.id===savedActiveRoute)?savedActiveRoute:routes[0].id;let activeSegmentId=activeRoute().activeSegmentId;let routePoints=activeSegment().points;
let selectedRegion=null,routeMarkers=[],boundaryRequest=0;
let placementMode=null,movingPointId=null,probeMode=false,profileCursorMarker=null,profileHoverDistance=null;
let selectedPointId=null,suppressMarkerClickUntil=0,routingMode='magnet';
const elevationCache=new Map();try{for(const [key,value] of JSON.parse(localStorage.getItem('trailmap.terrainLab.elevationCache')||'[]'))if(Array.isArray(value))elevationCache.set(key,value)}catch{}
let unitSystem='imperial';try{unitSystem=localStorage.getItem('trailmap.terrainLab.units')||'imperial'}catch{}const scaleControl=new maplibregl.ScaleControl({maxWidth:110,unit:unitSystem});
map.addControl(scaleControl,'bottom-left');document.querySelector('#units').value=unitSystem;
const regionList=document.querySelector('#region-list'),toast=document.querySelector('#toast');
function activeRoute(){return routes.find(r=>r.id===activeRouteId)||routes[0]}
function activeSegment(){const route=activeRoute();return route.segments.find(s=>s.id===activeSegmentId)||route.segments[0]}
function allRoutePoints(route){return route.segments.flatMap(segment=>segment.points)}
function serializeStoredLeg(leg){
  const copy={...leg,coordinates:copyLegCoordinates(leg.coordinates||[]),routingMode:normalizeRoutingMode(leg.routingMode)};
  if(Array.isArray(leg.parts))copy.parts=leg.parts.map(part=>({...part,coordinates:copyLegCoordinates(part.coordinates||[])}));
  return copy;
}
function persistRoutes(){try{localStorage.setItem('trailmap.terrainLab.routes',JSON.stringify(routes.map(route=>({id:route.id,name:route.name,activeSegmentId:route.activeSegmentId,segments:route.segments.map(segment=>({id:segment.id,name:segment.name,color:segment.color,points:segment.points.map(point=>({...point,coordinates:[...point.coordinates]})),geometry:segment.geometry||[],hidden:false,draftLegModes:{...(segment.draftLegModes||{})},legs:(segment.legs??segment.savedLegs)?.map(serializeStoredLeg),elevation:segment.profile?.samples?{samples:segment.profile.samples.map(sample=>({distanceMeters:sample.distance,elevationMeters:sample.elevation,coordinates:sample.coordinate,legIndex:sample.legIndex})),gainMeters:segment.profile.stats?.gain??null,lossMeters:segment.profile.stats?.loss??null,distanceMeters:(segment.distance||0)*1000}:segment.savedElevation})),pins:route.pins||[]}))));localStorage.setItem('trailmap.terrainLab.activeRoute',activeRouteId)}catch{}}
const undoStacks=new Map(),UNDO_LIMIT=100;
let undoTransactionKey=null;
function cloneRouteSnapshot(snapshot){return JSON.parse(JSON.stringify(snapshot))}
function routeEditSnapshot(route){
  const segment=route.segments[0];
  return{
    name:route.name,
    segment:{id:segment.id,name:segment.name,color:segment.color},
    points:segment.points.map(point=>({...point,coordinates:[...point.coordinates]})),
    draftLegModes:{...(segment.draftLegModes||{})}
  };
}
function updateUndoState(){
  const button=document.querySelector('#undo-route');
  if(!button)return;
  const count=undoStacks.get(activeRouteId)?.length||0;
  button.disabled=!count;
  button.title='Undo route edit';
  button.setAttribute('aria-label',count?`Undo route edit (${count} available)`:'Undo route edit');
}
function pushUndoSnapshot(route=activeRoute()){
  if(!route?.segments?.[0])return;
  const stack=undoStacks.get(route.id)||[];
  stack.push(routeEditSnapshot(route));
  while(stack.length>UNDO_LIMIT)stack.shift();
  undoStacks.set(route.id,stack);
  undoTransactionKey=null;
  updateUndoState();
}
function pushUndoTransaction(key,route=activeRoute()){
  if(undoTransactionKey===key)return;
  pushUndoSnapshot(route);
  undoTransactionKey=key;
}
function endUndoTransaction(key=null){
  if(key===null||undoTransactionKey===key)undoTransactionKey=null;
}
function undoActiveRouteEdit(){
  const route=activeRoute(),stack=undoStacks.get(route.id),snapshot=stack?.pop();
  updateUndoState();
  if(!snapshot)return;
  endUndoTransaction();
  const restored=cloneRouteSnapshot(snapshot),segment=route.segments[0];
  route.name=restored.name;
  segment.name=restored.segment.name;
  segment.color=restored.segment.color;
  segment.points=restored.points;
  segment.draftLegModes=restored.draftLegModes;
  segment.hidden=false;
  route.activeSegmentId=segment.id;
  activeSegmentId=segment.id;
  routePoints=segment.points;
  selectedPointId=null;
  setPlacement(null);
  renumberPointOrders();
  persistRoutes();
  renderRouteList();
  renderWaypointList();
  renderSelectedPointEditor();
  syncWaypointMarkers();
  updateRoute();
  toastMessage('Route edit undone');
}
function renumberPointOrders(){const unique=new Map();for(const route of routes)for(const point of allRoutePoints(route))if(!unique.has(point.id))unique.set(point.id,point.order);const ordered=[...unique.entries()].sort((a,b)=>a[1]-b[1]);const order=new Map(ordered.map(([id],i)=>[id,i+1]));for(const route of routes)for(const point of allRoutePoints(route))point.order=order.get(point.id);nextPointOrder=order.size+1}
renumberPointOrders();
regions.forEach((r,i)=>{const button=document.createElement('button');button.className='region-card';button.innerHTML=`<span class="region-thumb">${r.icon}</span><span class="region-info"><b>${r.name}</b><small>${r.detail}</small></span><span class="region-arrow">›</span>`;button.addEventListener('click',()=>selectRegion(r,button));regionList.append(button);if(i===0)button.classList.add('active');});
document.getElementById('frame-glacier').onclick=()=>{const r=regions.find(x=>x.id==='glacier');if(r)selectRegion(r,null);};
function selectRegion(region,button){
  exitLab3D();selectedRegion=region;syncLab3DAvailability();syncLayerMenu();
  document.querySelectorAll('.region-card').forEach(x=>x.classList.remove('active'));
  button?.classList.add('active');document.querySelector('#area-name').textContent=region.name;
  if (!labCompareMode) {
    map.flyTo({center:region.center,zoom:region.zoom,duration:950});
    setPlacement(null);loadPilotNetwork(region);loadPilotBoundaries(region);
  }
  updateTahoeVector();updateAllHydroVectors();
}
function reloadComparisonRegion(settings, previous) {
  exitLab3D(); // The terrain mesh references a separate copy of the outgoing DEM source.
  const prefix = `${previous.region}-`;
  const {layers, sources} = map.getStyle();
  for (const {id} of layers) if (id.startsWith(prefix)) map.removeLayer(id);
  for (const id of Object.keys(sources)) if (id.startsWith(prefix)) map.removeSource(id);
  compareArtifactSet = settings.artifactSet;
  if (settings.region === 'tahoe') ensureTahoeVector();
  else ensureHydroVector(settings.region);
  // Washington uses its exact pack footprint, not the old pilot rectangles.
  // The DEM mask is below vector layers; it is not a cartographic boundary.
  const washington = Boolean(HYDRO_PACKS[settings.region]?.footprint);
  for (const id of ['coverage-outside-dim', 'coverage-outline-line']) {
    map.setLayoutProperty(id, 'visibility', washington ? 'none' : 'visible');
    map.moveLayer(id);
  }
  selectRegion(regions.find(region => region.id === settings.region), null);
}
function connectLabComparison() {
  TrailMapAB.connectLab({
    host: window, map,
    initialSettings: {region: selectedRegion.id, terrain: false, hillshadeIntensity: null},
    applySettings(settings, previous) {
      if (!regions.some(region => region.id === settings.region)) return;
      const reload = settings.region !== previous.region || settings.artifactSet !== previous.artifactSet
        || settings.mapStyle !== previous.mapStyle;
      if (reload) reloadComparisonRegion(settings, previous);
      if (reload || settings.hillshadeIntensity !== previous.hillshadeIntensity
          || settings.hillshadeHighlight !== previous.hillshadeHighlight
          || settings.hillshadeShadow !== previous.hillshadeShadow) {
        compareHillshadeIntensity = settings.hillshadeIntensity;
        compareHillshadeHighlight = settings.hillshadeHighlight;
        compareHillshadeShadow = settings.hillshadeShadow;
        applyLabHillshade();
      }
      if (reload || settings.trailDetail !== previous.trailDetail || settings.trackDetail !== previous.trackDetail) {
        // Compare-only trail clutter probe. Tracks live on their own layer pair
        // (${region}-tracks/-track-casing), so every treatment is a pure
        // zoom-driven interpolation that fades smoothly instead of stepping.
        for (const region of ['tahoe', ...Object.keys(HYDRO_PACKS)]) {
          for (const [suffix, baseline] of [['tracks', 0.96], ['track-casing', 0.55]]) {
            const id = `${region}-${suffix}`;
            if (!map.getLayer(id)) continue;
            map.setPaintProperty(id, 'line-opacity', settings.trackDetail === 'quiet'
              ? baseline * 0.4
              : settings.trackDetail === 'zoomfade'
                ? ['interpolate', ['linear'], ['zoom'], 10, baseline * 0.35, 11.5, baseline * 0.7, 12.5, baseline]
              : settings.trackDetail === 'zoomfade-fast'
                ? ['interpolate', ['linear'], ['zoom'], 10, baseline * 0.4, 11, baseline * 0.75, 12, baseline]
                : baseline);
          }
          for (const [suffix, baseline] of [['trails', 0.96], ['trail-casing', 0.55]]) {
            const id = `${region}-${suffix}`;
            if (!map.getLayer(id)) continue;
            map.setPaintProperty(id, 'line-opacity', settings.trailDetail === 'quiet'
              ? ['interpolate', ['linear'], ['zoom'], 10, baseline * 0.45, 12, baseline * 0.65, 14, baseline]
              : baseline);
          }
        }
      }
      if (reload || settings.roadDetail !== previous.roadDetail) {
        // Compare-only visual clutter probe: minor roads sit on their own layer
        // (${region}-roads-minor); major roads always stay at full opacity.
        for (const region of ['tahoe', ...Object.keys(HYDRO_PACKS)]) {
          const id = `${region}-roads-minor`;
          if (!map.getLayer(id)) continue;
          map.setPaintProperty(id, 'line-opacity', settings.roadDetail === 'quiet'
            ? 0.28
            : settings.roadDetail === 'zoomfade'
              ? ['interpolate', ['linear'], ['zoom'], 10, 0.25, 11.5, 0.55, 12.5, 0.96]
            : settings.roadDetail === 'zoomfade-fast'
              ? ['interpolate', ['linear'], ['zoom'], 10, 0.3, 11, 0.65, 12, 0.96]
              : 0.96);
        }
      }
      if (reload || settings.roadColor !== previous.roadColor || settings.roadTone !== previous.roadTone) {
        // Compare-only line-identity probe: roads shift to a cooler steel tone
        // so they cannot be mistaken for the warm brown trail network.
        const roadColor = settings.roadColor === 'steel' ? '#8ea3b5' : (settings.roadTone === 'muted' ? '#9aa4ad' : '#cbd3d8');
        for (const region of ['tahoe', ...Object.keys(HYDRO_PACKS)]) {
          for (const suffix of ['roads', 'roads-minor']) {
            const id = `${region}-${suffix}`;
            if (map.getLayer(id)) map.setPaintProperty(id, 'line-color', roadColor);
          }
        }
      }
      if (reload || settings.trailLine !== previous.trailLine) {
        // Compare-only line-type probe: trails and tracks become dashed so the
        // trail network reads differently from solid road lines at a glance.
        for (const region of ['tahoe', ...Object.keys(HYDRO_PACKS)]) {
          for (const suffix of ['trails', 'tracks']) {
            const id = `${region}-${suffix}`;
            if (!map.getLayer(id)) continue;
            if (settings.trailLine === 'dashed') {
              map.setPaintProperty(id, 'line-dasharray', [1.6, 1.1]);
            } else {
              map.setPaintProperty(id, 'line-dasharray', ['literal', [1, 0]]);
            }
          }
        }
      }
      if (reload || settings.labelFade !== previous.labelFade) {
        // Compare-only label-timing probe: defer shifts every label layer's
        // zoom range one level later so labels appear closer-in instead of
        // crowding overview zooms. Contour labels stay untouched. Authored
        // min zooms are captured once before any shift so toggling the probe
        // restores the exact original range.
        const labelIds = [];
        for (const region of ['tahoe', ...Object.keys(HYDRO_PACKS)]) {
          for (const suffix of ['towns', 'peaks', 'park-labels', 'trails-labels', 'roads-labels', 'roads-minor-labels']) {
            labelIds.push(`${region}-${suffix}`);
          }
        }
        labelIds.push('tahoe-place-labels-major', 'tahoe-place-labels-minor', 'tahoe-poi-labels', 'tahoe-lake-labels', 'tahoe-pilot-place-labels');
        for (const id of labelIds) {
          const layer = map.getLayer(id);
          if (!layer) continue;
          if (!compareLabelMinZooms.has(id)) {
            compareLabelMinZooms.set(id, typeof layer.minzoom === 'number' ? layer.minzoom : 0);
          }
          const authored = compareLabelMinZooms.get(id);
          map.setLayerZoomRange(id, authored + (settings.labelFade === 'defer' ? 1 : 0), 24);
        }
      }
      if (reload || settings.labelColor !== previous.labelColor || settings.labelCrisp !== previous.labelCrisp) {
        // Compare-only label-proposal probes. cool-white moves every base-map
        // label to a neutral cool white that cannot be confused with the warm
        // trail color; strong gives halos a wider, sharper edge for crispness.
        // Contour labels are excluded. Authored paint values are captured once
        // per layer so toggling probes restores the exact original style.
        for (const layer of map.getStyle().layers) {
          if (layer.type !== 'symbol' || !layer.source || !String(layer.source).endsWith('-base')) continue;
          if (layer.id.includes('contour')) continue;
          if (!compareLabelPaint.has(layer.id)) {
            const paint = layer.paint || {};
            compareLabelPaint.set(layer.id, {
              color: paint['text-color'], haloWidth: paint['text-halo-width'], haloBlur: paint['text-halo-blur']
            });
          }
          const authored = compareLabelPaint.get(layer.id);
          let recolor = authored.color;
          if (settings.labelColor === 'cool-white') recolor = '#eef2f4';
          else if (settings.labelColor === 'warm-white') recolor = '#faf5ea';
          else if (settings.labelColor === 'lift') recolor = liftHexColor(authored.color, 0.35);
          map.setPaintProperty(layer.id, 'text-color', recolor);
          map.setPaintProperty(layer.id, 'text-halo-width', settings.labelCrisp === 'strong' ? 1.8 : authored.haloWidth);
          map.setPaintProperty(layer.id, 'text-halo-blur', settings.labelCrisp === 'strong' ? 0.1 : authored.haloBlur);
        }
      }
      if (reload || settings.roadTone !== previous.roadTone) {
        // Compare-only road color probe: the default light gray reads as too
        // bright at detail zooms; the muted tone lowers brightness without
        // changing opacity behavior.
        const tone = settings.roadTone === 'muted' ? '#9aa4ad' : '#cbd3d8';
        for (const region of ['tahoe', ...Object.keys(HYDRO_PACKS)]) {
          for (const suffix of ['roads', 'roads-minor']) {
            const id = `${region}-${suffix}`;
            if (map.getLayer(id)) map.setPaintProperty(id, 'line-color', tone);
          }
        }
      }
      if (settings.terrain !== Boolean(map.getTerrain())) {
        lab3DToggle.checked = settings.terrain;
        lab3DToggle.onchange();
      }
      // Theme application runs last so it wins over every legacy probe override.
      if (settings.mapStyle) applyCompareStyle(map, settings.region, settings.mapStyle);
    }
  });
}
map.on('load',async ()=>{
  map.addSource('pilot-network',{type:'geojson',data:{type:'FeatureCollection',features:[]}});
  map.addLayer({id:'pilot-roads',type:'line',source:'pilot-network',filter:['in',['get','highway'],['literal',['residential','unclassified','service','tertiary','secondary','primary','track','road','living_street']]],paint:{'line-color':'#cbd3d8','line-width':['interpolate',['linear'],['zoom'],9,.9,12,1.6,15,2.7],'line-opacity':.96}});
  map.addLayer({id:'pilot-trails',type:'line',source:'pilot-network',filter:['!', ['in',['get','highway'],['literal',['residential','unclassified','service','tertiary','secondary','primary','track','road','living_street']]]],paint:{'line-color':'#a3804f','line-width':['interpolate',['linear'],['zoom'],9,.9,12,1.8,15,3],'line-dasharray':[1.15,1.25],'line-opacity':.96}});
  map.addSource('pilot-boundaries',{type:'geojson',data:{type:'FeatureCollection',features:[]}});
  map.addLayer({id:'pilot-boundary-fill',type:'fill',source:'pilot-boundaries',paint:{'fill-color':['match',['get','agency'],'National Park','#c47769','National Forest','#698c76','State Park','#d39b58','BLM','#9c83ba','#9a9b96'],'fill-opacity':.10}});
  map.addLayer({id:'pilot-boundaries-line',type:'line',source:'pilot-boundaries',paint:{'line-color':['match',['get','agency'],'National Park','#c47769','National Forest','#698c76','State Park','#d39b58','BLM','#9c83ba','#9a9b96'],'line-width':1.5,'line-dasharray':[3,2],'line-opacity':.9}});
  ensureTahoeVector();
  if (!labCompareMode) for(const hydroId of Object.keys(HYDRO_PACKS))ensureHydroVector(hydroId);
  ensureCoverageLayers();
  selectedRegion=regions[0];
  applyLabHillshade();
  syncLab3DAvailability();
  updateTahoeVector();updateAllHydroVectors();syncLayerMenu();
  if (labCompareMode) {
    if (washingtonComparisonRequest) {
      const config = await washingtonComparisonRequest;
      if (config) registerWashingtonComparison(config);
      else console.warn('Staged Washington comparison pack configuration is unavailable.');
    }
    connectLabComparison();
    return; // No route/pin overlays, routing, or live pilot boundaries in a comparison.
  }
  renderRouteList();renderWaypointList();renderSelectedPointEditor();syncWaypointMarkers();renderPins();updateUndoState();recomputeAllRoutes();if(selectedRegion){loadPilotNetwork(selectedRegion);loadPilotBoundaries(selectedRegion)}
});
function showBoundaryPopup(e){const p=e.features?.[0]?.properties;if(!p)return;const content=document.createElement('div'),title=document.createElement('strong'),details=document.createElement('small');title.textContent=p.name||'Protected area';details.textContent=`${p.agency} · ${p.designation||p.Mang_Name||'Management area'} · PAD-US ${p.source_date||'current service'}`;content.append(title,document.createElement('br'),details);new maplibregl.Popup({closeButton:false}).setLngLat(e.lngLat).setDOMContent(content).addTo(map)}
const routingGraphs = new Map(), routingRequests = new Map();
function loadPilotNetwork(region) {
  if (!map.getSource('pilot-network') || routingGraphs.has(region.id) || routingRequests.has(region.id)) return;
  const status = document.querySelector('#route-state');
  if (selectedRegion?.id === region.id) status.textContent = 'Loading trail network…';
  const request = fetch(`/api/v1/routing-graph/${region.id}`)
    .then(response => {
      if (!response.ok) throw new Error(`Trail network returned ${response.status}`);
      return response.json();
    })
    .then(data => {
      routingGraphs.set(region.id, TrailRouting.createGraph(data));
      recomputeAllRoutes();
    })
    .catch(error => {
      if (selectedRegion?.id !== region.id) return;
      status.textContent = 'Trail network unavailable';
      toastMessage('Trail network unavailable. Unsnapped legs are shown with dashed lines.');
      console.warn('Could not load local trail network', error);
    })
    .finally(() => routingRequests.delete(region.id));
  routingRequests.set(region.id, request);
}
const boundaryCache=new Map();
async function loadPilotBoundaries(region){if(!map.getSource('pilot-boundaries'))return;const requestId=++boundaryRequest;const label=document.querySelector('#boundary-subtitle');if(label)label.textContent='Loading PAD-US…';map.getSource('pilot-boundaries').setData({type:'FeatureCollection',features:[]});try{let data=boundaryCache.get(region.id);if(!data){const [south,west,north,east]=region.bbox,where="State_Nm='CA' AND ((Mang_Name='NPS' AND Des_Tp='NP') OR (Mang_Name='USFS' AND Des_Tp='NF') OR (Mang_Name='SPR' AND Des_Tp='SP') OR Mang_Name='BLM')",params=new URLSearchParams({where,geometry:`${west},${south},${east},${north}`,geometryType:'esriGeometryEnvelope',inSR:'4326',spatialRel:'esriSpatialRelIntersects',outFields:'OBJECTID,Mang_Name,Mang_Type,Des_Tp,Unit_Nm,Loc_Nm,GIS_Src,Src_Date,Pub_Access,Source_PAID',outSR:'4326',returnGeometry:'true',f:'geojson'}),url='https://services.arcgis.com/v01gqwM5QqNysAAi/arcgis/rest/services/Manager_Name_PADUS/FeatureServer/0/query?'+params;const response=await fetch(url);if(!response.ok)throw new Error(`PAD-US returned ${response.status}`);data=await response.json();if(!data.features)throw new Error(data.error?.message||'PAD-US response has no features');data={type:'FeatureCollection',features:data.features.map(f=>{const p=f.properties,agency=p.Mang_Name==='NPS'?'National Park':p.Mang_Name==='USFS'?'National Forest':p.Mang_Name==='SPR'?'State Park':p.Mang_Name==='BLM'?'BLM':'Other';return{type:'Feature',id:p.OBJECTID,properties:{...p,agency,name:p.Unit_Nm||p.Loc_Nm||'Protected area',designation:p.Des_Tp,source_date:p.Src_Date},geometry:f.geometry}})};boundaryCache.set(region.id,data)}if(requestId!==boundaryRequest)return;map.getSource('pilot-boundaries').setData(data);const count=data.features.length;if(label)label.textContent=`PAD-US · ${count} area${count===1?'':'s'}`;filterAgencies()}catch(err){if(requestId!==boundaryRequest)return;if(label)label.textContent='PAD-US unavailable · retry region';toastMessage('Could not load PAD-US pilot boundaries. The map and route tools are still available.');console.warn('PAD-US boundary load failed',err)}}
const TAHOE_BASE_LAYERS=['tahoe-landcover-fill','tahoe-water-fill','tahoe-water-line-river','tahoe-water-line-stream','tahoe-water-line-intermittent','tahoe-hillshade'];
const TAHOE_LABEL_LAYERS=['tahoe-service-labels-overnight','tahoe-service-labels-facilities','tahoe-place-labels-towns','tahoe-place-labels-peaks','tahoe-place-labels-peaks-ele','tahoe-place-labels-landforms','tahoe-place-labels-trailheads','tahoe-place-labels-sources','tahoe-water-area-labels','tahoe-water-area-labels-minor','tahoe-water-line-labels','tahoe-transportation-labels-trails-major','tahoe-transportation-labels-trails','tahoe-transportation-labels-trails-ref','tahoe-transportation-labels-refs','tahoe-transportation-labels-roads-major','tahoe-transportation-labels-roads-minor'];
const TAHOE_CONTOUR_LAYERS=['tahoe-contours-minor','tahoe-contours-index','tahoe-contour-labels'];
const HYDRO_PACKS = {
  glacier: {
    base: 'glacier-national-park-base.pmtiles',
    terrain: 'glacier-terrain.pmtiles',
    contours: 'glacier-contours.pmtiles',
    majorTrails: ['Pacific Crest Trail','Icefield Parkway','Going-to-the-Sun Road','Highline Trail','Grinnell Glacier Trail','Iceberg Lake Trail','Hidden Lake Trail','Avalanche Lake Trail','Cracker Lake Trail','Siyeh Pass Trail']
  },
  'santa-cruz': {
    base: 'santa-cruz-mountains-base.pmtiles',
    terrain: 'santa-cruz-mountains-terrain.pmtiles',
    contours: 'santa-cruz-mountains-contours.pmtiles',
    majorTrails: ['Skyline To The Sea Trail','Skyline-to-the-Sea Trail','Berry Creek Falls Trail','Sunset Trail','Saratoga Gap Trail','Ridge Trail']
  },
  yosemite: {
    base: 'yosemite-national-park-base.pmtiles',
    terrain: 'yosemite-terrain.pmtiles',
    contours: 'yosemite-contours.pmtiles',
    majorTrails: ['John Muir Trail','Mist Trail','Yosemite Falls Trail','Four Mile Trail','Panorama Trail','Half Dome Trail','Clouds Rest Trail']
  }
};
function registerWashingtonComparison({bounds, footprint, camera, variants}) {
  const [west,south,east,north] = bounds;
  for (const {id, name, files, attribution} of variants) {
    regions.push({id, name, ...camera, bbox:[south,west,north,east]});
    HYDRO_PACKS[id] = {footprint, attribution, majorTrails:['Pacific Crest Trail', 'Wonderland Trail'],
      base:files.base.url, contours:files.contours.url, terrain:files.terrain?.url,
      terrainTileSize:files.terrain?.tileSize, terrainEncoding:files.terrain?.demEncoding};
    if (files.terrain) LAB_TERRAIN[id] = {
      source:`${id}-terrain`, hillshade:`${id}-hillshade`, fadeFrom:12, fadeTo:15
    };
  }
}
const HYDRO_BASE_SUFFIXES=['orientation-ocean-fill','state-outside-mask','water-fill','water-line-river','water-line-stream','water-line-intermittent','hillshade','terrain-mask'];
const HYDRO_LABEL_SUFFIXES=['orientation-marine-labels-ocean','orientation-marine-labels-sea','orientation-marine-labels-detail','service-labels-overnight','service-labels-facilities','place-labels','water-area-labels','water-line-labels','transportation-labels-trails-major','transportation-labels-trails','transportation-labels-trails-ref','transportation-labels-refs','transportation-labels-roads-major','transportation-labels-roads-minor'];
const OSM_WATER_FILL_FILTER=['all',['==',['geometry-type'],'Polygon'],['any',
  ['==',['get','natural'],'water'],
  ['in',['get','natural'],['literal',['bay','strait']]],
  ['in',['get','water'],['literal',['sea','ocean','sound']]]
]];
const WASHINGTON_ORIENTATION_OVERLAY_URL='data/washington-orientation-overlay.geojson';
const WASHINGTON_STATE_OUTSIDE_MASK_URL='data/washington-state-outside-mask.geojson';
function usesWashingtonOrientationOverlay(id,files){return Boolean(files.footprint)&&id.startsWith('washington-ultralight')}
const HYDRO_TRAIL_SUFFIXES=['roads','roads-minor','trail-casing','track-casing','trails','tracks','places'];
const HYDRO_CONTOUR_SUFFIXES=['contours-minor','contours-index','contour-labels'];
function hydroLayers(id,suffixes){return suffixes.map(suffix=>`${id}-${suffix}`)}
const mapLayerPrefs={labels:labCompareMode||localStorage.getItem('trailmap.terrainLab.layer.labels')!=='false',contours:labCompareMode||localStorage.getItem('trailmap.terrainLab.layer.contours')!=='false'};
const TAHOE_TRAIL_LAYERS=['tahoe-roads','tahoe-roads-minor','tahoe-trail-casing','tahoe-track-casing','tahoe-trails','tahoe-tracks','tahoe-places'];
const TAHOE_BOUNDARY_LAYERS=['tahoe-boundary-fill','tahoe-boundary-line'];
function ensureTahoeVector(){
  if(map.getSource('tahoe-base'))return;
  map.addLayer({id:'tahoe-background',type:'background',paint:{'background-color':'#20242a'}});
  map.addSource('tahoe-base',{type:'vector',url:regionalArtifactURL('base.pmtiles'),attribution:'Map data © OpenStreetMap contributors · Boundaries © USGS PAD-US'});
  map.addSource('tahoe-terrain',{type:'raster-dem',url:regionalArtifactURL('terrain.pmtiles'),encoding:'terrarium',tileSize:256,attribution:'Elevation © USGS 3DEP'});
  map.addSource('tahoe-contours',{type:'vector',url:regionalArtifactURL('contours.pmtiles'),attribution:'Elevation © USGS 3DEP'});
  map.addLayer({id:'tahoe-landcover-fill',type:'fill',source:'tahoe-base','source-layer':'landcover',paint:{'fill-color':'#3a4a3a','fill-opacity':.16}});
  map.addLayer({id:'tahoe-hillshade',type:'hillshade',source:'tahoe-terrain',paint:{'hillshade-exaggeration':.45,'hillshade-shadow-color':'#1c2126','hillshade-highlight-color':'#f4efe4','hillshade-accent-color':'#8b8378'}});
  map.addLayer({id:'tahoe-water-fill',type:'fill',source:'tahoe-base','source-layer':'water',filter:OSM_WATER_FILL_FILTER,paint:{'fill-color':'#274b5f','fill-opacity':['interpolate',['linear'],['zoom'],6,.45,9,.65]}});
  map.addLayer({id:'tahoe-boundary-fill',type:'fill',source:'tahoe-base','source-layer':'boundary',paint:{'fill-color':['match',['get','agency'],'National Park','#c47769','National Forest','#698c76','State Park','#d39b58','BLM','#9c83ba','#9a9b96'],'fill-opacity':.10}});
  map.addLayer({id:'tahoe-boundary-line',type:'line',source:'tahoe-base','source-layer':'boundary',paint:{'line-color':['match',['get','agency'],'National Park','#c47769','National Forest','#698c76','State Park','#d39b58','BLM','#9c83ba','#9a9b96'],'line-width':1.5,'line-dasharray':[3,2],'line-opacity':.9}});
  map.addLayer({id:'tahoe-water-line-river',type:'line',source:'tahoe-base','source-layer':'water',minzoom:8,filter:['all',['==',['geometry-type'],'LineString'],['==',['get','waterway'],'river'],['!=',['coalesce',['get','source'],''],'USGS GNIS']],paint:{'line-color':'#4f7f9b','line-width':['interpolate',['linear'],['zoom'],8,.8,11,1.8,15,2.6],'line-opacity':['interpolate',['linear'],['zoom'],8,0,9.5,.75]}});
  map.addLayer({id:'tahoe-water-line-stream',type:'line',source:'tahoe-base','source-layer':'water',minzoom:11,filter:['all',['==',['geometry-type'],'LineString'],['==',['get','waterway'],'stream'],['!=',['get','intermittent'],'yes'],['!=',['coalesce',['get','source'],''],'USGS GNIS']],paint:{'line-color':'#4f7f9b','line-width':['interpolate',['linear'],['zoom'],11,.6,13,1.1,15,1.5],'line-opacity':['interpolate',['linear'],['zoom'],11,0,12.5,.6]}});
  map.addLayer({id:'tahoe-water-line-intermittent',type:'line',source:'tahoe-base','source-layer':'water',minzoom:12.5,filter:['all',['==',['geometry-type'],'LineString'],['any',['==',['get','intermittent'],'yes'],['==',['get','waterway'],'canal']],['!=',['coalesce',['get','source'],''],'USGS GNIS']],paint:{'line-color':'#55788f','line-width':['interpolate',['linear'],['zoom'],12.5,.6,15,1.4],'line-dasharray':[3,2],'line-opacity':['interpolate',['linear'],['zoom'],12.5,0,14,.45]}});
  map.addLayer({id:'tahoe-contours-minor',type:'line',source:'tahoe-contours','source-layer':'contour',filter:['!',['==',['get','index'],true]],paint:{'line-color':'#b6aa8d','line-width':['interpolate',['linear'],['zoom'],12,.35,15,.55],'line-opacity':['interpolate',['linear'],['zoom'],12,0,13.5,.32,15,.45]}});
  map.addLayer({id:'tahoe-contours-index',type:'line',source:'tahoe-contours','source-layer':'contour',filter:['==',['get','index'],true],paint:{'line-color':'#b6aa8d','line-width':['interpolate',['linear'],['zoom'],10,.8,13,1.15,15,1.5],'line-opacity':['interpolate',['linear'],['zoom'],10,0,11.5,.4,13.5,.6]}});
  map.addLayer({id:'tahoe-contour-labels',type:'symbol',source:'tahoe-contours','source-layer':'contour',filter:['==',['get','index'],true],layout:{'symbol-placement':'line','text-field':['concat',['to-string',['round',['*',['get','elevation_m'],3.28084]]],' ft'],'text-font':['Noto Sans Regular'],'text-size':9,'symbol-spacing':400,'text-max-angle':30,'text-optional':true},paint:{'text-color':'#d8cdb4','text-halo-color':'#20242a','text-halo-width':1.2,'text-opacity':['interpolate',['linear'],['zoom'],7,0,9,.3,11,.62]}});
  map.addLayer({id:'tahoe-service-labels-overnight',type:'symbol',source:'tahoe-base','source-layer':'place',minzoom:10,filter:['all',['has','name'],['any',['in',['get','poi_class'],['literal',['campsite','lodge','shelter']]],['in',['get','tourism'],['literal',['camp_site','camp_pitch','alpine_hut','wilderness_hut','chalet','hotel','motel','guest_house','hostel']]],['in',['get','building'],['literal',['lodge','hut','chalet','chateau','hotel','cabin','guest_house']]]]],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,9.5,14,12],'text-offset':[0,.8],'text-anchor':'top','symbol-sort-key':['match',['get','poi_class'],'campsite',14,'lodge',15,'shelter',16,30],'text-optional':true},paint:{'text-color':'#efc791','text-halo-color':'#20242a','text-halo-width':1.5,'text-opacity':['interpolate',['linear'],['zoom'],10,0,11,.9]}});
  map.addLayer({id:'tahoe-service-labels-facilities',type:'symbol',source:'tahoe-base','source-layer':'place',minzoom:12,filter:['all',['has','name'],['any',['in',['get','poi_class'],['literal',['visitor_center','ranger_station','toilets','drinking_water','parking','outdoor_shop']]],['in',['get','amenity'],['literal',['visitor_centre','ranger_station','toilets','drinking_water','parking','restaurant','cafe','convenience']]],['in',['get','shop'],['literal',['outdoor','sports']]],['==',['get','tourism'],'information']]],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],12,8.5,15,10.5],'text-offset':[0,.8],'text-anchor':'top','symbol-sort-key':['match',['get','poi_class'],'visitor_center',18,'ranger_station',19,'outdoor_shop',20,28],'text-optional':true},paint:{'text-color':'#d5d9dc','text-halo-color':'#20242a','text-halo-width':1.4,'text-opacity':['interpolate',['linear'],['zoom'],12,0,13,.85]}});
  map.addLayer({id:'tahoe-roads',type:'line',source:'tahoe-base','source-layer':'transportation',filter:['in',['get','highway'],['literal',['tertiary','secondary','primary']]],paint:{'line-color':'#cbd3d8','line-opacity':.96,'line-width':['interpolate',['linear'],['zoom'],9,.9,12,1.6,15,2.7]}});
  map.addLayer({id:'tahoe-roads-minor',type:'line',source:'tahoe-base','source-layer':'transportation',filter:['in',['get','highway'],['literal',['living_street','service','residential','unclassified','road']]],paint:{'line-color':'#cbd3d8','line-opacity':.96,'line-width':['interpolate',['linear'],['zoom'],9,.9,12,1.6,15,2.7]}});
  map.addLayer({id:'tahoe-trail-casing',type:'line',source:'tahoe-base','source-layer':'transportation',filter:['in',['get','highway'],['literal',['path','footway','bridleway','steps','pedestrian','cycleway']]],paint:{'line-color':'#17191d','line-width':['interpolate',['linear'],['zoom'],9,2.4,12,3.2,15,4.6],'line-opacity':.55}});
  map.addLayer({id:'tahoe-track-casing',type:'line',source:'tahoe-base','source-layer':'transportation',filter:['==',['get','highway'],'track'],paint:{'line-color':'#17191d','line-width':['interpolate',['linear'],['zoom'],9,2.4,12,3.2,15,4.6],'line-opacity':.55}});
  map.addLayer({id:'tahoe-trails',type:'line',source:'tahoe-base','source-layer':'transportation',filter:['in',['get','highway'],['literal',['path','footway','bridleway','steps','pedestrian','cycleway']]],paint:{'line-color':'#a3804f','line-width':['interpolate',['linear'],['zoom'],9,1.1,12,1.8,15,3],'line-opacity':.96}});
  map.addLayer({id:'tahoe-tracks',type:'line',source:'tahoe-base','source-layer':'transportation',filter:['==',['get','highway'],'track'],paint:{'line-color':'#a3804f','line-width':['interpolate',['linear'],['zoom'],9,1.1,12,1.8,15,3],'line-opacity':.96}});
  map.addLayer({id:'tahoe-places',type:'circle',source:'tahoe-base','source-layer':'place',minzoom:12,paint:{'circle-radius':3,'circle-color':'#e8e4d8','circle-stroke-color':'#20242a','circle-stroke-width':1,'circle-opacity':.85}});
  map.addLayer({id:'tahoe-place-labels-towns',type:'symbol',source:'tahoe-base','source-layer':'place',minzoom:7,filter:['all',['has','name'],['==',['get','kind'],'place']],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],8,11,14,14],'text-offset':[0,.9],'text-anchor':'top','text-letter-spacing':.08,'symbol-sort-key':6,'text-optional':true},paint:{'text-color':'#f5efdf','text-halo-color':'#20242a','text-halo-width':1.5,'text-halo-blur':.4,'text-opacity':['interpolate',['linear'],['zoom'],7,0,8.5,.95]}});
  map.addLayer({id:'tahoe-place-labels-peaks',type:'symbol',source:'tahoe-base','source-layer':'place',minzoom:9.5,maxzoom:11.5,filter:['all',['has','name'],['==',['get','kind'],'peak']],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,11,14,14],'text-offset':[0,.9],'text-anchor':'top','symbol-sort-key':15,'text-optional':true},paint:{'text-color':'#f0eadb','text-halo-color':'#20242a','text-halo-width':1.5,'text-halo-blur':.4,'text-opacity':['interpolate',['linear'],['zoom'],9.5,0,11,.95]}});
  map.addLayer({id:'tahoe-place-labels-peaks-ele',type:'symbol',source:'tahoe-base','source-layer':'place',minzoom:11.5,filter:['all',['has','name'],['==',['get','kind'],'peak']],layout:{'text-field':['case',['has','ele'],['concat',['get','name'],'\n',['to-string',['round',['*',['to-number',['get','ele']],3.28084]]],' ft'],['get','name']],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,11,14,14],'text-offset':[0,.9],'text-anchor':'top','symbol-sort-key':15,'text-optional':true},paint:{'text-color':'#f0eadb','text-halo-color':'#20242a','text-halo-width':1.5,'text-halo-blur':.4,'text-opacity':['interpolate',['linear'],['zoom'],9.5,0,11,.95]}});
  map.addLayer({id:'tahoe-place-labels-landforms',type:'symbol',source:'tahoe-base','source-layer':'place',minzoom:11,filter:['all',['has','name'],['in',['get','kind'],['literal',['ridge','valley','flat','basin','saddle','range']]]],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],11,10,14,12.5],'text-offset':[0,.9],'text-anchor':'top','text-letter-spacing':.14,'symbol-sort-key':25,'text-optional':true},paint:{'text-color':'#dfd9ca','text-halo-color':'#20242a','text-halo-width':1.4,'text-halo-blur':.4,'text-opacity':['interpolate',['linear'],['zoom'],11,0,12.5,.85]}});
  map.addLayer({id:'tahoe-place-labels-trailheads',type:'symbol',source:'tahoe-base','source-layer':'place',minzoom:11.5,filter:['all',['has','name'],['in',['get','kind'],['literal',['trailhead','campsite']]]],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],12,10,15,11],'text-offset':[0,.9],'text-anchor':'top','symbol-sort-key':18,'text-optional':true},paint:{'text-color':'#f0e4ce','text-halo-color':'#20242a','text-halo-width':1.3,'text-halo-blur':.4,'text-opacity':['interpolate',['linear'],['zoom'],11.5,0,13,.95]}});
  map.addLayer({id:'tahoe-place-labels-sources',type:'symbol',source:'tahoe-base','source-layer':'place',minzoom:13,filter:['all',['has','name'],['in',['get','kind'],['literal',['spring','viewpoint','toilet']]]],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],13,9,15,10.5],'text-offset':[0,.9],'text-anchor':'top','symbol-sort-key':35,'text-optional':true},paint:{'text-color':'#cfc8b8','text-halo-color':'#20242a','text-halo-width':1.2,'text-halo-blur':.4,'text-opacity':['interpolate',['linear'],['zoom'],13,0,14,.9]}});
  map.addLayer({id:'tahoe-water-area-labels',type:'symbol',source:'tahoe-base','source-layer':'water',minzoom:6,filter:['all',['has','name'],['==',['geometry-type'],'Polygon'],['<',['coalesce',['get','label_rank'],999999],1000]],layout:{'symbol-placement':'point','symbol-sort-key':['coalesce',['get','label_rank'],999999],'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],9,12,14,16],'text-optional':true},paint:{'text-color':'#9fc8dc','text-halo-color':'#20242a','text-halo-width':1.5,'text-opacity':['interpolate',['linear'],['zoom'],6,0,7.5,1]}});
  map.addLayer({id:'tahoe-water-area-labels-minor',type:'symbol',source:'tahoe-base','source-layer':'water',minzoom:11.5,filter:['all',['has','name'],['==',['geometry-type'],'Polygon'],['>=',['coalesce',['get','label_rank'],999999],1000]],layout:{'symbol-placement':'point','symbol-sort-key':['coalesce',['get','label_rank'],999999],'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],12,9,15,11],'text-optional':true},paint:{'text-color':'#9fc8dc','text-halo-color':'#20242a','text-halo-width':1.4,'text-opacity':['interpolate',['linear'],['zoom'],11.5,0,13,.9]}});
  map.addLayer({id:'tahoe-water-line-labels',type:'symbol',source:'tahoe-base','source-layer':'water',minzoom:9,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['!=',['coalesce',['get','source'],''],'USGS GNIS'],['any',['==',['get','waterway'],'river'],['all',['==',['get','waterway'],'stream'],['!=',['get','intermittent'],'yes']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],11,9,14,12],'symbol-spacing':380,'text-max-angle':35,'text-keep-upright':true,'text-optional':true},paint:{'text-color':'#8ec2dc','text-halo-color':'#20242a','text-halo-width':1.4,'text-opacity':['interpolate',['linear'],['zoom'],9,0,10.5,.9]}});
  map.addLayer({id:'tahoe-transportation-labels-trails-major',type:'symbol',source:'tahoe-base','source-layer':'transportation',minzoom:10,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['path','footway','track','bridleway','steps','pedestrian','cycleway']]],['in',['get','name'],['literal',['Pacific Crest Trail','Tahoe Rim Trail','Rubicon Trail','Glen Alpine Trail','Glen Alpine Loop Trail','Round Lake Trail','Twin Lakes Trail','Echo Lakes Trail','Mount Tallac Trail','Angora Ridge Trail']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,12,14,15],'symbol-spacing':450,'text-keep-upright':true,'text-max-angle':35,'symbol-sort-key':11,'text-optional':true},paint:{'text-color':'#ecd8b2','text-halo-color':'#20242a','text-halo-width':1.4,'text-opacity':['interpolate',['linear'],['zoom'],10,0,11.5,1]}});
  map.addLayer({id:'tahoe-transportation-labels-trails',type:'symbol',source:'tahoe-base','source-layer':'transportation',minzoom:11.5,maxzoom:13.5,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['path','footway','track','bridleway','steps','pedestrian','cycleway']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],12,10,15,12.5],'symbol-spacing':380,'text-keep-upright':true,'text-max-angle':30,'symbol-sort-key':22,'text-optional':true},paint:{'text-color':'#e4d4b8','text-halo-color':'#20242a','text-halo-width':1.3,'text-opacity':['interpolate',['linear'],['zoom'],11.5,0,13,.92]}});
  map.addLayer({id:'tahoe-transportation-labels-trails-ref',type:'symbol',source:'tahoe-base','source-layer':'transportation',minzoom:13.5,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['path','footway','track','bridleway','steps','pedestrian','cycleway']]]],layout:{'symbol-placement':'line','text-field':['case',['has','ref'],['concat',['get','name'],' · ',['get','ref']],['get','name']],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],12,10,15,12.5],'symbol-spacing':380,'text-keep-upright':true,'text-max-angle':30,'symbol-sort-key':22,'text-optional':true},paint:{'text-color':'#e4d4b8','text-halo-color':'#20242a','text-halo-width':1.3,'text-opacity':['interpolate',['linear'],['zoom'],11.5,0,13,.92]}});
  map.addLayer({id:'tahoe-transportation-labels-refs',type:'symbol',source:'tahoe-base','source-layer':'transportation',minzoom:12.5,filter:['all',['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['path','footway','track','bridleway','steps','pedestrian','cycleway']]],['!', ['has','name']],['has','ref']],layout:{'symbol-placement':'line','text-field':['get','ref'],'text-font':['Noto Sans Regular'],'text-size':9.5,'symbol-spacing':380,'text-keep-upright':true,'text-max-angle':35,'symbol-sort-key':32,'text-optional':true},paint:{'text-color':'#d8c8a8','text-halo-color':'#20242a','text-halo-width':1.2,'text-opacity':['interpolate',['linear'],['zoom'],12.5,0,14,.85]}});
  map.addLayer({id:'tahoe-transportation-labels-roads-major',type:'symbol',source:'tahoe-base','source-layer':'transportation',minzoom:10.5,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['primary','secondary','tertiary','road']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':10,'symbol-spacing':400,'text-keep-upright':true,'text-max-angle':35,'symbol-sort-key':24,'text-optional':true},paint:{'text-color':'#c8c3b8','text-halo-color':'#20242a','text-halo-width':1.3,'text-opacity':['interpolate',['linear'],['zoom'],10.5,0,12,.85]}});
  map.addLayer({id:'tahoe-transportation-labels-roads-minor',type:'symbol',source:'tahoe-base','source-layer':'transportation',minzoom:13.5,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['unclassified','residential','service','living_street']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],13,9,15,10.5],'symbol-spacing':420,'text-keep-upright':true,'text-max-angle':35,'symbol-sort-key':48,'text-optional':true},paint:{'text-color':'#aba69c','text-halo-color':'#20242a','text-halo-width':1.2,'text-opacity':['interpolate',['linear'],['zoom'],13.5,0,14.5,.75]}});
  for(const id of [...TAHOE_BASE_LAYERS,...TAHOE_TRAIL_LAYERS,...TAHOE_BOUNDARY_LAYERS,...TAHOE_LABEL_LAYERS,...TAHOE_CONTOUR_LAYERS])if(map.getLayer(id))map.setLayoutProperty(id,'visibility','none');
}
function addWashingtonOrientationBase(id){
  const sourceId=`${id}-orientation-overlay`;
  if(!map.getSource(sourceId))map.addSource(sourceId,{type:'geojson',data:WASHINGTON_ORIENTATION_OVERLAY_URL,attribution:'Made with Natural Earth · public domain'});
  map.addLayer({id:`${id}-orientation-ocean-fill`,type:'fill',source:sourceId,filter:['==',['get','role'],'ocean-fill'],paint:{'fill-color':'#274b5f','fill-opacity':['interpolate',['linear'],['zoom'],5,.62,9,.78]}});
}
function addWashingtonOrientationLabels(id){
  const sourceId=`${id}-orientation-overlay`;
  if(!map.getSource(sourceId))return;
  // Natural Earth publishes scale ranges per feature. GeoJSON sources cannot
  // vary a layer minzoom per feature, so these three class layers follow the
  // source ranges closely without inventing or renaming any marine feature.
  const specs=[
    ['ocean',['==',['get','featurecla'],'ocean'],5,7,['interpolate',['linear'],['zoom'],5,.72,6,.95,6.5,.85,7,0],['interpolate',['linear'],['zoom'],5,11.5,6.5,14],.16,'uppercase'],
    ['sea',['==',['get','featurecla'],'sea'],5.9,10.5,['interpolate',['linear'],['zoom'],5.9,0,6.5,.82,9,.95,10.5,0],['interpolate',['linear'],['zoom'],6,10.5,9,13,10.5,13.5],.1,'none'],
    ['detail',['in',['get','featurecla'],['literal',['strait','sound']]],7.45,10.5,['interpolate',['linear'],['zoom'],7.45,0,8,.86,10,.9,10.5,0],['interpolate',['linear'],['zoom'],7.5,9.5,10,11.5],.04,'none']
  ];
  for(const [suffix,classFilter,minzoom,maxzoom,opacity,size,letterSpacing,transform] of specs){
    map.addLayer({id:`${id}-orientation-marine-labels-${suffix}`,type:'symbol',source:sourceId,minzoom,maxzoom,
      filter:['all',['==',['get','role'],'marine-label'],classFilter],
      layout:{'symbol-placement':'point','text-field':['get','name'],'text-font':['Open Sans Regular'],'text-size':size,'text-transform':transform,'text-letter-spacing':letterSpacing,'text-padding':5,'text-max-width':12,'text-optional':true},
      paint:{'text-color':'#9fc8dc','text-halo-color':'#20242a','text-halo-width':1.35,'text-halo-blur':.2,'text-opacity':opacity}});
  }
}
function ensureHydroVector(id){
  const files = HYDRO_PACKS[id];
  if(map.getSource(`${id}-base`))return;
  const artifactURL = file => files.footprint ? `pmtiles://${location.origin}${file}` : regionalArtifactURL(file);
  map.addLayer({id:`${id}-background`,type:'background',paint:{'background-color':'#20242a'}});
  map.addSource(`${id}-base`,{type:'vector',url:artifactURL(files.base),attribution:files.attribution||'Map data © OpenStreetMap contributors'});
  if (files.terrain) map.addSource(`${id}-terrain`,{type:'raster-dem',url:artifactURL(files.terrain),encoding:files.terrainEncoding||'terrarium',tileSize:files.terrainTileSize||256,attribution:files.attribution||'Elevation © USGS 3DEP'});
  map.addSource(`${id}-contours`,{type:'vector',url:artifactURL(files.contours),attribution:files.attribution||'Elevation © USGS 3DEP'});
  if (files.terrain) {
    map.addLayer({id:`${id}-hillshade`,type:'hillshade',source:`${id}-terrain`,paint:{'hillshade-exaggeration':.45,'hillshade-shadow-color':'#1c2126','hillshade-highlight-color':'#f4efe4','hillshade-accent-color':'#8b8378'}});
    // DEM bounds limit tile requests, not the pixels in intersecting tiles.
    map.addSource(`${id}-terrain-mask`,{type:'geojson',data:files.footprint ? inversePackFootprint(files.footprint) : inverseFootprintGeoJSON([COVERAGE_FOOTPRINTS[id]])});
    map.addLayer({id:`${id}-terrain-mask`,type:'fill',source:`${id}-terrain-mask`,paint:{'fill-color':'#20242a','fill-antialias':false}});
  }
  if (usesWashingtonOrientationOverlay(id,files)) addWashingtonOrientationBase(id);
  map.addLayer({id:`${id}-water-fill`,type:'fill',source:`${id}-base`,'source-layer':'water',filter:OSM_WATER_FILL_FILTER,paint:{'fill-color':'#274b5f','fill-opacity':['interpolate',['linear'],['zoom'],6,.25,7,.5]}});
  map.addLayer({id:`${id}-water-line-river`,type:'line',source:`${id}-base`,'source-layer':'water',minzoom:8,filter:['all',['==',['geometry-type'],'LineString'],['==',['get','waterway'],'river'],['!=',['coalesce',['get','source'],''],'USGS GNIS']],paint:{'line-color':'#4f7f9b','line-width':['interpolate',['linear'],['zoom'],8,.8,11,1.8,15,2.6],'line-opacity':['interpolate',['linear'],['zoom'],8,0,9.5,.75]}});
  map.addLayer({id:`${id}-water-line-stream`,type:'line',source:`${id}-base`,'source-layer':'water',minzoom:11,filter:['all',['==',['geometry-type'],'LineString'],['==',['get','waterway'],'stream'],['!=',['get','intermittent'],'yes'],['!=',['coalesce',['get','source'],''],'USGS GNIS']],paint:{'line-color':'#4f7f9b','line-width':['interpolate',['linear'],['zoom'],11,.6,13,1.1,15,1.5],'line-opacity':['interpolate',['linear'],['zoom'],11,0,12.5,.6]}});
  map.addLayer({id:`${id}-water-line-intermittent`,type:'line',source:`${id}-base`,'source-layer':'water',minzoom:12.5,filter:['all',['==',['geometry-type'],'LineString'],['any',['==',['get','intermittent'],'yes'],['==',['get','waterway'],'canal']],['!=',['coalesce',['get','source'],''],'USGS GNIS']],paint:{'line-color':'#55788f','line-width':['interpolate',['linear'],['zoom'],12.5,.6,15,1.4],'line-dasharray':[3,2],'line-opacity':['interpolate',['linear'],['zoom'],12.5,0,14,.45]}});
  map.addLayer({id:`${id}-contours-minor`,type:'line',source:`${id}-contours`,'source-layer':'contour',filter:['!',['==',['get','index'],true]],paint:{'line-color':'#b6aa8d','line-width':['interpolate',['linear'],['zoom'],12,.35,15,.55],'line-opacity':['interpolate',['linear'],['zoom'],12,0,13.5,.32,15,.45]}});
  map.addLayer({id:`${id}-contours-index`,type:'line',source:`${id}-contours`,'source-layer':'contour',filter:['==',['get','index'],true],paint:{'line-color':'#b6aa8d','line-width':['interpolate',['linear'],['zoom'],10,.8,13,1.15,15,1.5],'line-opacity':['interpolate',['linear'],['zoom'],10,0,11.5,.4,13.5,.6]}});
  map.addLayer({id:`${id}-contour-labels`,type:'symbol',source:`${id}-contours`,'source-layer':'contour',filter:['==',['get','index'],true],layout:{'symbol-placement':'line','text-field':['concat',['to-string',['round',['*',['get','elevation_m'],3.28084]]],' ft'],'text-font':['Noto Sans Regular'],'text-size':9,'symbol-spacing':400,'text-max-angle':30,'text-optional':true},paint:{'text-color':'#d8cdb4','text-halo-color':'#20242a','text-halo-width':1.2,'text-opacity':['interpolate',['linear'],['zoom'],7,0,9,.3,11,.62]}});
  map.addLayer({id:`${id}-roads`,type:'line',source:`${id}-base`,'source-layer':'transportation',filter:['in',['get','highway'],['literal',files.footprint?['tertiary','secondary','primary','trunk','motorway']:['tertiary','secondary','primary']]],paint:{'line-color':'#cbd3d8','line-opacity':.96,'line-width':['interpolate',['linear'],['zoom'],9,.9,12,1.6,15,2.7]}});
  map.addLayer({id:`${id}-roads-minor`,type:'line',source:`${id}-base`,'source-layer':'transportation',filter:['in',['get','highway'],['literal',['living_street','service','residential','unclassified','road']]],paint:{'line-color':'#cbd3d8','line-opacity':.96,'line-width':['interpolate',['linear'],['zoom'],9,.9,12,1.6,15,2.7]}});
  map.addLayer({id:`${id}-trail-casing`,type:'line',source:`${id}-base`,'source-layer':'transportation',filter:['in',['get','highway'],['literal',['path','footway','bridleway','steps','pedestrian','cycleway']]],paint:{'line-color':'#17191d','line-width':['interpolate',['linear'],['zoom'],9,2.4,12,3.2,15,4.6],'line-opacity':0.55}});
  map.addLayer({id:`${id}-track-casing`,type:'line',source:`${id}-base`,'source-layer':'transportation',filter:['==',['get','highway'],'track'],paint:{'line-color':'#17191d','line-width':['interpolate',['linear'],['zoom'],9,2.4,12,3.2,15,4.6],'line-opacity':0.55}});
  map.addLayer({id:`${id}-trails`,type:'line',source:`${id}-base`,'source-layer':'transportation',filter:['in',['get','highway'],['literal',['path','footway','bridleway','steps','pedestrian','cycleway']]],paint:{'line-color':'#a3804f','line-width':['interpolate',['linear'],['zoom'],9,1.1,12,1.8,15,3],'line-opacity':0.96}});
  map.addLayer({id:`${id}-tracks`,type:'line',source:`${id}-base`,'source-layer':'transportation',filter:['==',['get','highway'],'track'],paint:{'line-color':'#a3804f','line-width':['interpolate',['linear'],['zoom'],9,1.1,12,1.8,15,3],'line-opacity':0.96}});
  map.addLayer({id:`${id}-service-labels-overnight`,type:'symbol',source:`${id}-base`,'source-layer':'place',minzoom:10,filter:['all',['has','name'],['any',['in',['get','poi_class'],['literal',['campsite','lodge','shelter']]],['in',['get','tourism'],['literal',['camp_site','camp_pitch','alpine_hut','wilderness_hut','chalet','hotel','motel','guest_house','hostel']]],['in',['get','building'],['literal',['lodge','hut','chalet','chateau','hotel','cabin','guest_house']]]]],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,9.5,14,12],'text-offset':[0,.8],'text-anchor':'top','symbol-sort-key':['match',['get','poi_class'],'campsite',14,'lodge',15,'shelter',16,30],'text-optional':true},paint:{'text-color':'#efc791','text-halo-color':'#20242a','text-halo-width':1.5,'text-opacity':['interpolate',['linear'],['zoom'],10,0,11,.9]}});
  map.addLayer({id:`${id}-service-labels-facilities`,type:'symbol',source:`${id}-base`,'source-layer':'place',minzoom:12,filter:['all',['has','name'],['any',['in',['get','poi_class'],['literal',['visitor_center','ranger_station','toilets','drinking_water','parking','outdoor_shop']]],['in',['get','amenity'],['literal',['visitor_centre','ranger_station','toilets','drinking_water','parking','restaurant','cafe','convenience']]],['in',['get','shop'],['literal',['outdoor','sports']]],['==',['get','tourism'],'information']]],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],12,8.5,15,10.5],'text-offset':[0,.8],'text-anchor':'top','symbol-sort-key':['match',['get','poi_class'],'visitor_center',18,'ranger_station',19,'outdoor_shop',20,28],'text-optional':true},paint:{'text-color':'#d5d9dc','text-halo-color':'#20242a','text-halo-width':1.4,'text-opacity':['interpolate',['linear'],['zoom'],12,0,13,.85]}});
  map.addLayer({id:`${id}-places`,type:'circle',source:`${id}-base`,'source-layer':'place',minzoom:12,paint:{'circle-radius':3,'circle-color':'#e8e4d8','circle-stroke-color':'#20242a','circle-stroke-width':1,'circle-opacity':0.85}});
  map.addLayer({id:`${id}-place-labels`,type:'symbol',source:`${id}-base`,'source-layer':'place',minzoom:8,filter:['all',['has','name'],['in',['get','kind'],['literal',['peak','saddle','place','valley','ridge','basin','flat','range']]]],layout:{'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,10,14,13],'text-offset':[0,0.9],'text-anchor':'top','text-optional':true},paint:{'text-color':'#f0eadb','text-halo-color':'#20242a','text-halo-width':1.5,'text-halo-blur':0.4,'text-opacity':['interpolate',['linear'],['zoom'],8,0,10,.85,13,1]}});
  map.addLayer({id:`${id}-water-area-labels`,type:'symbol',source:`${id}-base`,'source-layer':'water',minzoom:5,filter:['all',['has','name'],['==',['geometry-type'],'Polygon']],layout:{'symbol-placement':'point','symbol-sort-key':['coalesce',['get','label_rank'],999999],'text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,10,14,13],'text-optional':true},paint:{'text-color':'#9fc8dc','text-halo-color':'#20242a','text-halo-width':1.5,'text-opacity':['interpolate',['linear'],['zoom'],8,0,10,1]}});
  // Natural Earth's low-zoom marine names are fallback orientation labels, so
  // they win collisions against overlapping OSM area labels only through their
  // scale-limited z5-z10.5 window; detailed OSM water labels take over beyond it.
  if (usesWashingtonOrientationOverlay(id,files)) addWashingtonOrientationLabels(id);
  map.addLayer({id:`${id}-water-line-labels`,type:'symbol',source:`${id}-base`,'source-layer':'water',minzoom:9,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['!=',['coalesce',['get','source'],''],'USGS GNIS'],['any',['==',['get','waterway'],'river'],['all',['==',['get','waterway'],'stream'],['!=',['get','intermittent'],'yes']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],11,9,14,12],'symbol-spacing':380,'text-max-angle':35,'text-keep-upright':true,'text-optional':true},paint:{'text-color':'#8ec2dc','text-halo-color':'#20242a','text-halo-width':1.4,'text-opacity':['interpolate',['linear'],['zoom'],9,0,10.5,.9]}});
  map.addLayer({id:`${id}-transportation-labels-trails-major`,type:'symbol',source:`${id}-base`,'source-layer':'transportation',minzoom:10,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['path','footway','track','bridleway','steps','pedestrian','cycleway']]],['in',['get','name'],['literal',files.majorTrails]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],10,12,14,15],'symbol-spacing':450,'text-keep-upright':true,'text-max-angle':35,'symbol-sort-key':11,'text-optional':true},paint:{'text-color':'#ecd8b2','text-halo-color':'#20242a','text-halo-width':1.4,'text-opacity':['interpolate',['linear'],['zoom'],10,0,11.5,1]}});
  map.addLayer({id:`${id}-transportation-labels-trails`,type:'symbol',source:`${id}-base`,'source-layer':'transportation',minzoom:11.5,maxzoom:13.5,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['path','footway','track','bridleway','steps','pedestrian','cycleway']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],12,10,15,12.5],'symbol-spacing':380,'text-keep-upright':true,'text-max-angle':30,'symbol-sort-key':22,'text-optional':true},paint:{'text-color':'#e4d4b8','text-halo-color':'#20242a','text-halo-width':1.3,'text-opacity':['interpolate',['linear'],['zoom'],11.5,0,13,.92]}});
  map.addLayer({id:`${id}-transportation-labels-trails-ref`,type:'symbol',source:`${id}-base`,'source-layer':'transportation',minzoom:13.5,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['path','footway','track','bridleway','steps','pedestrian','cycleway']]]],layout:{'symbol-placement':'line','text-field':['case',['has','ref'],['concat',['get','name'],' · ',['get','ref']],['get','name']],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],12,10,15,12.5],'symbol-spacing':380,'text-keep-upright':true,'text-max-angle':30,'symbol-sort-key':22,'text-optional':true},paint:{'text-color':'#e4d4b8','text-halo-color':'#20242a','text-halo-width':1.3,'text-opacity':['interpolate',['linear'],['zoom'],11.5,0,13,.92]}});
  map.addLayer({id:`${id}-transportation-labels-refs`,type:'symbol',source:`${id}-base`,'source-layer':'transportation',minzoom:12.5,filter:['all',['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['path','footway','track','bridleway','steps','pedestrian','cycleway']]],['!', ['has','name']],['has','ref']],layout:{'symbol-placement':'line','text-field':['get','ref'],'text-font':['Noto Sans Regular'],'text-size':9.5,'symbol-spacing':380,'text-keep-upright':true,'text-max-angle':35,'symbol-sort-key':32,'text-optional':true},paint:{'text-color':'#d8c8a8','text-halo-color':'#20242a','text-halo-width':1.2,'text-opacity':['interpolate',['linear'],['zoom'],12.5,0,14,.85]}});
  map.addLayer({id:`${id}-transportation-labels-roads-major`,type:'symbol',source:`${id}-base`,'source-layer':'transportation',minzoom:10.5,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['primary','secondary','tertiary','road','trunk','motorway']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':10,'symbol-spacing':400,'text-keep-upright':true,'text-max-angle':35,'symbol-sort-key':24,'text-optional':true},paint:{'text-color':'#c8c3b8','text-halo-color':'#20242a','text-halo-width':1.3,'text-opacity':['interpolate',['linear'],['zoom'],10.5,0,12,.85]}});
  map.addLayer({id:`${id}-transportation-labels-roads-minor`,type:'symbol',source:`${id}-base`,'source-layer':'transportation',minzoom:13.5,filter:['all',['has','name'],['==',['geometry-type'],'LineString'],['in',['get','highway'],['literal',['unclassified','residential','service','living_street']]]],layout:{'symbol-placement':'line','text-field':['get','name'],'text-font':['Noto Sans Regular'],'text-size':['interpolate',['linear'],['zoom'],13,9,15,10.5],'symbol-spacing':420,'text-keep-upright':true,'text-max-angle':35,'symbol-sort-key':48,'text-optional':true},paint:{'text-color':'#aba69c','text-halo-color':'#20242a','text-halo-width':1.2,'text-opacity':['interpolate',['linear'],['zoom'],13.5,0,14.5,.75]}});
  if(files.footprint){
    map.addSource(`${id}-state-outside`,{type:'geojson',data:WASHINGTON_STATE_OUTSIDE_MASK_URL});
    map.addLayer({id:`${id}-state-outside-mask`,type:'fill',source:`${id}-state-outside`,paint:{'fill-color':'#f2e8d3','fill-opacity':['interpolate',['linear'],['zoom'],5,.34,8,.42,12,.5]}});
  }
  for(const lid of [...hydroLayers(id,HYDRO_BASE_SUFFIXES),...hydroLayers(id,HYDRO_TRAIL_SUFFIXES),...hydroLayers(id,HYDRO_LABEL_SUFFIXES),...hydroLayers(id,HYDRO_CONTOUR_SUFFIXES)])if(map.getLayer(lid))map.setLayoutProperty(lid,'visibility','none');
}
function setTahoeLayerVisibility(ids,on){for(const id of ids)if(map.getLayer(id))map.setLayoutProperty(id,'visibility',on?'visible':'none')}
function updateTahoeVector(){
  const on=selectedRegion?.id==='tahoe';
  const trails=true,bounds=true;
  if(map.getLayer('tahoe-background'))map.setLayoutProperty('tahoe-background','visibility',on?'visible':'none');
  const pilotTrails='none',pilotBounds='none';
  for(const id of ['pilot-trails','pilot-roads'])if(map.getLayer(id))map.setLayoutProperty(id,'visibility',pilotTrails);
  for(const id of ['pilot-boundary-fill','pilot-boundaries-line'])if(map.getLayer(id))map.setLayoutProperty(id,'visibility',pilotBounds);
  setTahoeLayerVisibility(TAHOE_BASE_LAYERS,on);
  setTahoeLayerVisibility(TAHOE_TRAIL_LAYERS,on&&trails);
  setTahoeLayerVisibility(TAHOE_BOUNDARY_LAYERS,on&&bounds);
  setTahoeLayerVisibility(TAHOE_LABEL_LAYERS,on&&mapLayerPrefs.labels);
  setTahoeLayerVisibility(TAHOE_CONTOUR_LAYERS,on&&mapLayerPrefs.contours);
}
function updateHydroVector(id){
  const on=selectedRegion?.id===id;
  if(map.getLayer(`${id}-background`))map.setLayoutProperty(`${id}-background`,'visibility',on?'visible':'none');
  setHydroLayerVisibility(hydroLayers(id,HYDRO_BASE_SUFFIXES),on);
  setHydroLayerVisibility(hydroLayers(id,HYDRO_TRAIL_SUFFIXES),on);
  setHydroLayerVisibility(hydroLayers(id,HYDRO_LABEL_SUFFIXES),on&&mapLayerPrefs.labels);
  setHydroLayerVisibility(hydroLayers(id,HYDRO_CONTOUR_SUFFIXES),on&&mapLayerPrefs.contours);
}
function updateAllHydroVectors(){for(const id of Object.keys(HYDRO_PACKS))updateHydroVector(id)}
function setHydroLayerVisibility(ids,on){for(const id of ids)if(map.getLayer(id))map.setLayoutProperty(id,'visibility',on?'visible':'none')}
const layerMenu=document.querySelector('#map-layer-menu'),layerMenuButton=document.querySelector('#layer-menu-button'),labelToggle=document.querySelector('#labels-layer-toggle'),contourToggle=document.querySelector('#contours-layer-toggle');
labelToggle.checked=mapLayerPrefs.labels;contourToggle.checked=mapLayerPrefs.contours;
function syncLayerMenu(){const hasLocal=selectedRegion?.id==='tahoe'||Object.keys(HYDRO_PACKS).includes(selectedRegion?.id);for(const toggle of [labelToggle,contourToggle])toggle.disabled=!hasLocal;document.querySelector('#layer-menu-footnote').textContent=hasLocal?'Offline vector layers':'Select a built map region to manage its layers';}
function setLayerMenu(open){layerMenu.classList.toggle('hidden',!open);layerMenuButton.setAttribute('aria-expanded',String(open));if(open)syncLayerMenu()}
layerMenuButton.onclick=()=>setLayerMenu(layerMenu.classList.contains('hidden'));document.querySelector('#close-layer-menu').onclick=()=>setLayerMenu(false);
labelToggle.onchange=()=>{mapLayerPrefs.labels=labelToggle.checked;localStorage.setItem('trailmap.terrainLab.layer.labels',String(labelToggle.checked));updateTahoeVector();updateAllHydroVectors()};
contourToggle.onchange=()=>{mapLayerPrefs.contours=contourToggle.checked;localStorage.setItem('trailmap.terrainLab.layer.contours',String(contourToggle.checked));updateTahoeVector();updateAllHydroVectors()};
document.addEventListener('keydown',event=>{if(event.key==='Escape')setLayerMenu(false)});
function filterAgencies(){if(!map.getLayer('pilot-boundaries-line'))return;if(!document.querySelector('[data-agency]'))return;const selected=[...document.querySelectorAll('[data-agency]:checked')].map(x=>x.dataset.agency);const filter=['in',['get','agency'],['literal',selected]];['pilot-boundaries-line','pilot-boundary-fill','tahoe-boundary-line','tahoe-boundary-fill'].forEach(id=>{if(map.getLayer(id))map.setFilter(id,filter)})}

let touchStart = null, previousTap = null, lastTouchPlacement = -Infinity;
function placeOnMap(event) {
  if (labCompareMode || !document.querySelector('#print-overlay').classList.contains('hidden') || probeMode || map.getTerrain()) return false;
  const coordinates = [event.lngLat.lng, event.lngLat.lat];
  if (placementMode === 'pin') placePin(coordinates);
  else if (placementMode === 'move') moveRoutePoint(movingPointId, coordinates);
  else addRoutePoint(coordinates);
  return true;
}
map.on('click', event => {
  if (probeMode && document.querySelector('#print-overlay').classList.contains('hidden')) inspectProbe(event);
});
map.on('dblclick', event => {
  if (performance.now() - lastTouchPlacement >= 450) placeOnMap(event);
});
map.on('touchstart', event => {
  touchStart = event.originalEvent.touches.length === 1 ? {point: event.point, time: performance.now()} : null;
  if (!touchStart) previousTap = null;
});
map.on('touchmove', event => {
  if (touchStart && event.point.dist(touchStart.point) > 14) touchStart = previousTap = null;
});
map.on('touchcancel', () => { touchStart = previousTap = null; });
map.on('touchend', event => {
  const start = touchStart;
  touchStart = null;
  const now = performance.now();
  if (!start || event.originalEvent.touches.length || now - start.time > 320 || event.point.dist(start.point) > 14) {
    previousTap = null;
    return;
  }
  if (previousTap && now - previousTap.time <= 320 && event.point.dist(previousTap.point) <= 20) {
    previousTap = null;
    if (placeOnMap(event)) lastTouchPlacement = now;
  } else {
    previousTap = {point: event.point, time: now};
  }
});
function setProbe(on){probeMode=!!on&&!placementMode;document.querySelector('#probe-tool').classList.toggle('active',probeMode);document.querySelector('#probe-banner').classList.toggle('hidden',!probeMode);map.getCanvas().style.cursor=probeMode?'crosshair':''}
document.querySelector('#probe-tool').onclick=()=>setProbe(!probeMode);document.querySelector('#stop-probe').onclick=()=>setProbe(false);
function inspectProbe(e){const features=map.queryRenderedFeatures(e.point,{layers:['pilot-trails','pilot-roads','pilot-boundaries-line','tahoe-trails','tahoe-trail-casing','tahoe-roads','tahoe-boundary-line','tahoe-water-line-river','tahoe-water-line-stream','tahoe-water-line-intermittent','tahoe-water-fill','tahoe-landcover-fill','glacier-trails','glacier-roads','glacier-water-line-river','glacier-water-line-stream','glacier-water-line-intermittent','glacier-water-fill'].filter(id=>map.getLayer(id))});const f=features[0],p=f?.properties||{},coords=`${e.lngLat.lat.toFixed(6)}, ${e.lngLat.lng.toFixed(6)}`,box=document.createElement('div'),title=document.createElement('strong'),desc=document.createElement('small'),copy=document.createElement('button');box.className='probe-popup';title.textContent=f?(p.name||p.Unit_Nm||p.highway||'Mapped feature'):'Location probe';desc.textContent=`${coords} · ${f?(p.agency||p.highway||p.designation||'Map feature'):'No mapped feature at this point'}`;copy.className='probe-copy';copy.textContent='Copy coordinates';copy.onclick=async()=>{try{await navigator.clipboard.writeText(coords);toastMessage('Coordinates copied')}catch{toastMessage(`Coordinates: ${coords}`)}};box.append(title,document.createElement('br'),desc,document.createElement('br'),copy);new maplibregl.Popup({closeButton:true,offset:12}).setLngLat(e.lngLat).setDOMContent(box).addTo(map)}
function setPlacement(mode,id=null){
  if (mode) exitLab3D();
  touchStart = previousTap = null;
  placementMode = mode;
  movingPointId = id;
  if (mode) setProbe(false);
  document.querySelector('#placement-banner').classList.toggle('hidden', !mode);
  const pointButton = document.querySelector('#add-waypoint');
  pointButton.classList.toggle('active', mode === 'add');
  pointButton.setAttribute('aria-pressed', String(mode === 'add'));
  pinPlace.setAttribute('aria-pressed', String(mode === 'pin'));
  document.querySelector('#map-mode-label').textContent = 'Drag to pan · double-click or double-tap to place';
  const action = mode === 'pin' ? 'place the pin' : mode === 'move'
    ? `move ${routePoints.find(point => point.id === id)?.name || 'the point'}` : 'add a point';
  document.querySelector('#placement-message').textContent = `Double-click or double-tap the map to ${action}.`;
  map.getCanvas().style.cursor = mode ? 'copy' : '';
}
const pinIcons = new Map([
  ['marker', ['●', 'Marker']],
  ['campsite', ['⛺', 'Campsite']],
  ['campfire', ['🔥', 'Campfire']],
  ['water', ['💧', 'Water']],
  ['trailhead', ['🥾', 'Trailhead']],
  ['viewpoint', ['⛰', 'Viewpoint']]
]);

let pins = [];
try {
  const saved = JSON.parse(localStorage.getItem('trailmap.terrainLab.pins') || '[]');
  if (Array.isArray(saved)) pins = saved.filter(pin =>
    typeof pin?.id === 'string' && typeof pin.name === 'string' &&
    pinIcons.has(pin.icon) && validCoordinate(pin.coordinate));
} catch {}

const pinSelect = document.querySelector('#pin-select');
const pinName = document.querySelector('#pin-name');
const pinIcon = document.querySelector('#pin-icon');
const pinPlace = document.querySelector('#add-pin');
const pinDelete = document.querySelector('#delete-pin');
const pinCoordinate = document.querySelector('#pin-coordinate');
let pinMarkers = [];

for (const [id, [glyph, label]] of pinIcons) pinIcon.add(new Option(glyph + ' ' + label, id));

function savePins() {
  try { localStorage.setItem('trailmap.terrainLab.pins', JSON.stringify(pins)); }
  catch { toastMessage('This browser could not save the pin changes.'); }
}

function pinLabel(pin) { return pin.name || pinIcons.get(pin.icon)[1]; }
function selectedPin() { return pins.find(pin => pin.id === pinSelect.value); }

function refreshPinPicker(id = pinSelect.value) {
  pinSelect.replaceChildren(new Option('New pin', ''), ...pins.map(pin => new Option(pinLabel(pin), pin.id)));
  pinSelect.value = pins.some(pin => pin.id === id) ? id : '';
}

function selectPin(id) {
  setPlacement(null);
  refreshPinPicker(id);
  const pin = selectedPin();
  pinName.value = pin?.name ?? '';
  pinIcon.value = pin?.icon ?? 'marker';
  pinCoordinate.value = pin ? pin.coordinate.slice().reverse().map(value => value.toFixed(6)).join(', ') : '';
  pinDelete.hidden = !pin;
  pinPlace.textContent = pin ? 'Move pin' : 'Pin';
  pinPlace.setAttribute('aria-label', pin ? 'Move pin' : 'Place pin');
}

function renderPins() {
  for (const marker of pinMarkers) marker.remove();
  pinMarkers = pins.map(pin => {
    const button = document.createElement('button');
    button.type = 'button';
    button.className = 'hiking-pin';
    button.textContent = pinIcons.get(pin.icon)[0];
    button.setAttribute('aria-label', 'Edit pin: ' + pinLabel(pin));
    button.title = pinLabel(pin);
    button.addEventListener('dblclick', event => event.stopPropagation());
    button.addEventListener('click', event => {
      event.stopPropagation();
      if (!exportOverlay.classList.contains('hidden')) return;
      selectPin(pin.id);
      pinSelect.focus();
    });
    return new maplibregl.Marker({element: button}).setLngLat(pin.coordinate).addTo(map);
  });
}

function placePin(coordinate) {
  const pin = selectedPin() ?? {id: crypto.randomUUID()};
  Object.assign(pin, {name: pinName.value.trim(), icon: pinIcon.value, coordinate});
  if (!pins.includes(pin)) pins.push(pin);
  savePins();
  renderPins();
  selectPin(pin.id);
  toastMessage('Map pin saved');
}

pinSelect.onchange = () => selectPin(pinSelect.value);
pinPlace.onclick = () => setPlacement(placementMode === 'pin' ? null : 'pin');
function savePinDetails() {
  const pin = selectedPin();
  if (!pin) return;
  pin.name = pinName.value.trim();
  pin.icon = pinIcon.value;
  savePins();
  refreshPinPicker(pin.id);
  renderPins();
}
pinName.onchange = pinIcon.onchange = savePinDetails;
pinDelete.onclick = () => {
  const pin = selectedPin();
  if (!pin || !window.confirm('Delete ' + pinLabel(pin) + '?')) return;
  pins = pins.filter(item => item !== pin);
  savePins();
  renderPins();
  selectPin('');
  pinPlace.focus();
};
document.querySelector('#pin-coordinate-form').onsubmit = event => {
  event.preventDefault();
  const pieces = pinCoordinate.value.trim().replaceAll('−', '-').split(',');
  const coordinate = pieces.every(value => value.trim()) ? pieces.map(Number).reverse() : [];
  const message = document.querySelector('#pin-message');
  if (!validCoordinate(coordinate)) {
    message.textContent = 'Enter latitude and longitude separated by a comma.';
    return;
  }
  message.textContent = '';
  placePin(coordinate);
  map.jumpTo({center: coordinate});
};
refreshPinPicker();
function pointDisplayColor(point,segment=activeSegment()){return point.color||segment.color}
function incomingLegColor(segment,legIndex){return segment.points[legIndex+1]?.color||segment.color}
function refreshLegLineColors(segment){
  for(const kind of ['network','direct'])for(const line of segment[kind]||[])line.color=incomingLegColor(segment,line.legIndex??0);
}
function refreshRoutePresentation(){
  for(const route of routes)for(const segment of route.segments)refreshLegLineColors(segment);
  syncWaypointMarkers();
  renderWaypointList();
  renderAllRouteLayers();
  drawProfile();
  renderSelectedPointEditor();
}
function findPointLocation(id,preferredRouteId=activeRouteId){
  const preferred=routes.find(route=>route.id===preferredRouteId);
  const ordered=preferred?[preferred,...routes.filter(route=>route!==preferred)]:routes;
  for(const route of ordered)for(const segment of route.segments){
    const index=segment.points.findIndex(point=>point.id===id);
    if(index>=0)return{route,segment,point:segment.points[index],index};
  }
  return null;
}
function selectPoint(id,routeId=activeRouteId,{focus=false}={}){
  endUndoTransaction();
  if(routeId!==activeRouteId)selectRoute(routeId);
  const location=findPointLocation(id,activeRouteId);
  if(!location||location.route.id!==activeRouteId)return;
  selectedPointId=id;
  setPlacement(null);
  renderWaypointList();
  syncWaypointMarkers();
  renderSelectedPointEditor();
  if(focus)document.querySelector('#selected-point-name')?.focus({preventScroll:true});
}
function clearPointSelection(){
  if(selectedPointId===null)return;
  endUndoTransaction();
  selectedPointId=null;
  renderWaypointList();
  syncWaypointMarkers();
  renderSelectedPointEditor();
}
function pruneDraftLegModes(segment){
  const ids=new Set(segment.points.map(point=>point.id));
  for(const key of Object.keys(segment.draftLegModes||{})){
    const [from,to]=key.split('->');
    if(!ids.has(from)||!ids.has(to))delete segment.draftLegModes[key];
  }
}
function addRoutePoint(coordinates){
  if(!validCoordinate(coordinates))return;
  const segment=activeSegment(),previous=segment.points.at(-1);
  pushUndoSnapshot(activeRoute());
  const order=nextPointOrder++;
  const point={id:crypto.randomUUID(),order,name:`Point ${order}`,coordinates:[...coordinates],color:previous?.color||segment.color};
  if(previous){
    segment.draftLegModes??={};
    segment.draftLegModes[legKey(previous,point)]=routingMode;
  }
  segment.points.push(point);
  routePoints=segment.points;
  setPlacement(null);
  persistRoutes();
  syncWaypointMarkers();
  renderWaypointList();
  updateRoute();
}
function moveRoutePoint(id,coordinates,routeId=activeRouteId){
  if(!validCoordinate(coordinates))return;
  const location=findPointLocation(id,routeId);
  if(!location)return;
  if(sameCoordinate(location.point.coordinates,coordinates)){setPlacement(null);return}
  pushUndoSnapshot(location.route);
  location.point.coordinates=[...coordinates];
  setPlacement(null);
  persistRoutes();
  syncWaypointMarkers();
  if(location.route.id===activeRouteId){
    renderWaypointList();
    renderSelectedPointEditor({forceCoordinates:true});
  }
  updateRoute();
}
function syncWaypointMarkers(){
  routeMarkers.forEach(marker=>marker.remove());
  routeMarkers=[];
  const points=new Map();
  routes.forEach(route=>route.segments.forEach(segment=>segment.points.forEach(point=>{
    if(segment.hidden)return;
    const current=points.get(point.id);
    if(!current||route.id===activeRouteId)points.set(point.id,{route,segment,point});
  })));
  for(const {route,segment,point} of points.values()){
    const el=document.createElement('button');
    el.type='button';
    el.className='waypoint-marker';
    el.classList.toggle('selected',route.id===activeRouteId&&point.id===selectedPointId);
    el.style.background=pointDisplayColor(point,segment);
    el.textContent=String(point.order);
    el.title=`${route.name} · Point ${point.order}: ${point.name}`;
    el.setAttribute('aria-label',`Select ${route.name} point ${point.order}: ${point.name}`);
    el.addEventListener('click',event=>{
      event.stopPropagation();
      if(performance.now()<suppressMarkerClickUntil)return;
      selectPoint(point.id,route.id);
    });
    el.addEventListener('dblclick',event=>event.stopPropagation());
    const marker=new maplibregl.Marker({element:el,draggable:!map.getTerrain()}).setLngLat(point.coordinates).addTo(map);
    marker.on('dragend',()=>{
      suppressMarkerClickUntil=performance.now()+400;
      if(activeRouteId!==route.id){endUndoTransaction();selectedPointId=null}
      activeRouteId=route.id;
      activeSegmentId=segment.id;
      route.activeSegmentId=segment.id;
      routePoints=segment.points;
      const ll=marker.getLngLat();
      moveRoutePoint(point.id,[ll.lng,ll.lat],route.id);
      renderRouteList();
    });
    routeMarkers.push(marker);
  }
}
function renderWaypointList(){
  const list=document.querySelector('#waypoint-list');
  list.replaceChildren();
  const guidance=document.querySelector('#planner-guidance');
  if(guidance)guidance.textContent=routePoints.length?'Add points along the route. Magnet follows trails where possible; Line makes only the next connector straight.':'Double-click or double-tap the map to add your starting point. Choose Magnet or Line for the next leg.';
  if(!routePoints.length){
    const empty=document.createElement('p');
    empty.className='empty-waypoints';
    empty.textContent='Double-click or double-tap the map to add a point.';
    list.append(empty);
    return;
  }
  const segment=activeSegment();
  routePoints.forEach(point=>{
    const row=document.createElement('div');
    row.className=`waypoint-row${point.id===selectedPointId?' selected':''}`;
    const select=document.createElement('button');
    select.type='button';
    select.className='waypoint-select';
    select.dataset.pointId=point.id;
    select.setAttribute('aria-pressed',String(point.id===selectedPointId));
    select.setAttribute('aria-label',`Select point ${point.order}: ${point.name}`);
    const badge=document.createElement('span');
    badge.className='waypoint-order';
    badge.style.background=pointDisplayColor(point,segment);
    badge.textContent=String(point.order);
    const label=document.createElement('span');
    label.className='waypoint-label';
    label.textContent=point.name;
    select.append(badge,label);
    select.onclick=event=>selectPoint(point.id,activeRouteId,{focus:event.detail===0});
    const move=document.createElement('button');
    move.type='button';
    move.className='waypoint-move';
    move.textContent='Move';
    move.setAttribute('aria-label',`Move point ${point.order}`);
    move.onclick=()=>{selectPoint(point.id,activeRouteId);setPlacement('move',point.id)};
    const remove=document.createElement('button');
    remove.type='button';
    remove.className='waypoint-delete';
    remove.textContent='×';
    remove.title=`Delete ${point.name}`;
    remove.setAttribute('aria-label',`Delete point ${point.order}`);
    remove.onclick=()=>deleteRoutePoint(point.id);
    row.append(select,move,remove);
    list.append(row);
  });
}
function deleteRoutePoint(id){
  const segment=activeSegment(),index=segment.points.findIndex(point=>point.id===id);
  if(index<0)return;
  pushUndoSnapshot(activeRoute());
  setPlacement(null);
  segment.points.splice(index,1);
  pruneDraftLegModes(segment);
  routePoints=segment.points;
  if(selectedPointId===id)selectedPointId=null;
  renumberPointOrders();
  persistRoutes();
  syncWaypointMarkers();
  renderWaypointList();
  renderSelectedPointEditor();
  updateRoute();
}
function renderRouteList(){
  const picker=document.querySelector('#route-picker');
  if(picker){
    picker.replaceChildren();
    routes.forEach((route,index)=>picker.add(new Option(`${index+1}. ${route.name}`,route.id,route.id===activeRouteId,route.id===activeRouteId)));
    picker.value=activeRouteId;
    const name=document.querySelector('#active-route-name');
    if(name&&name.value!==activeRoute().name)name.value=activeRoute().name;
  }
  const add=document.querySelector('#new-route');
  if(add)add.disabled=false;
  updateUndoState();
}
function selectRoute(id){
  endUndoTransaction();
  activeRouteId=id;
  activeSegmentId=activeRoute().segments[0].id;
  activeRoute().activeSegmentId=activeSegmentId;
  routePoints=activeSegment().points;
  selectedPointId=null;
  persistRoutes();
  setPlacement(null);
  renderRouteList();
  renderWaypointList();
  renderSelectedPointEditor();
  syncWaypointMarkers();
  renderAllRouteLayers();
  updateRoute();
}
document.querySelector('#new-route').onclick=()=>{
  const route=makeRoute(`Route ${routes.length+1}`);
  if(!route)return;
  routes.push(route);
  activeRouteId=route.id;
  activeSegmentId=route.segments[0].id;
  route.activeSegmentId=activeSegmentId;
  routePoints=activeSegment().points;
  selectedPointId=null;
  persistRoutes();
  renderRouteList();
  renderWaypointList();
  renderSelectedPointEditor();
  syncWaypointMarkers();
  renderAllRouteLayers();
  updateRoute();
};
document.querySelector('#route-picker').onchange=e=>selectRoute(e.target.value);
document.querySelector('#active-route-name').onchange=e=>{
  const route=activeRoute(),next=e.target.value.trim()||'Untitled route';
  if(route.name!==next)pushUndoSnapshot(route);
  route.name=next;
  e.target.value=route.name;
  persistRoutes();
  renderRouteList();
  syncWaypointMarkers();
  renderWaypointList();
  renderRouteStats();
};
document.querySelector('#save-route').onclick=()=>{
  const route=activeRoute(),next=document.querySelector('#active-route-name').value.trim()||'Untitled route';
  if(route.name!==next)pushUndoSnapshot(route);
  route.name=next;
  const saved=JSON.parse(localStorage.getItem('trailmap.terrainLab.savedRoutes')||'[]');
  const index=saved.findIndex(item=>item.id===route.id);
  const snapshot=JSON.parse(JSON.stringify(route));
  if(index<0)saved.push(snapshot);else saved[index]=snapshot;
  localStorage.setItem('trailmap.terrainLab.savedRoutes',JSON.stringify(saved));
  persistRoutes();
  document.querySelector('#route-state').textContent='SAVED';
  toastMessage(`${route.name} saved on this device.`);
  renderRouteList();
};
function deleteRouteLayers(id){
  for(const route of routes.filter(r=>r.id===id))for(const segment of route.segments)for(const kind of ['network','direct']){
    const sourceId=`route-${route.id}-${segment.id}-${kind}`,layerId=`${sourceId}-line`;
    if(map.getLayer(layerId))map.removeLayer(layerId);
    if(map.getSource(sourceId))map.removeSource(sourceId);
  }
}
function deleteRoute(id){
  const target=routes.find(route=>route.id===id);
  if(!target||!window.confirm(`Delete route “${target.name}”?`))return;
  deleteRouteLayers(id);
  undoStacks.delete(id);
  routes=routes.filter(route=>route.id!==id);
  let saved=[];
  try{saved=JSON.parse(localStorage.getItem('trailmap.terrainLab.savedRoutes')||'[]')}catch{}
  localStorage.setItem('trailmap.terrainLab.savedRoutes',JSON.stringify(saved.filter(route=>route.id!==id)));
  if(!routes.length){
    const replacement=makeRoute('New route');
    routes.push(replacement);
    activeRouteId=replacement.id;
  }else if(activeRouteId===id)activeRouteId=routes[0].id;
  activeSegmentId=activeRoute().segments[0].id;
  activeRoute().activeSegmentId=activeSegmentId;
  routePoints=activeSegment().points;
  selectedPointId=null;
  setPlacement(null);
  persistRoutes();
  renderRouteList();
  renderWaypointList();
  renderSelectedPointEditor();
  syncWaypointMarkers();
  renderAllRouteLayers();
  updateRoute();
}
document.querySelector('#delete-route').onclick=()=>deleteRoute(activeRouteId);

const pointEditor=document.querySelector('#selected-point-editor');
const pointEditorTitle=document.querySelector('#selected-point-title');
const pointNameInput=document.querySelector('#selected-point-name');
const pointLatInput=document.querySelector('#selected-point-lat');
const pointLonInput=document.querySelector('#selected-point-lon');
const pointCoordinateError=document.querySelector('#selected-point-coordinate-error');
const pointSwatches=document.querySelector('#selected-point-colors');
function selectedPointLocation(){
  if(selectedPointId===null)return null;
  const location=findPointLocation(selectedPointId,activeRouteId);
  return location?.route.id===activeRouteId?location:null;
}
for(const option of ROUTE_PALETTE){
  const swatch=document.createElement('button');
  swatch.type='button';
  swatch.className='selected-color-swatch';
  swatch.dataset.color=option.color;
  swatch.style.background=option.color;
  swatch.title=option.name;
  swatch.setAttribute('aria-label',`Point color ${option.name}`);
  swatch.setAttribute('aria-pressed','false');
  swatch.addEventListener('click',()=>{
    const location=selectedPointLocation();
    if(!location||location.point.color===option.color)return;
    pushUndoSnapshot(location.route);
    location.point.color=option.color;
    persistRoutes();
    refreshRoutePresentation();
  });
  pointSwatches?.append(swatch);
}
function renderSelectedPointEditor({forceCoordinates=false}={}){
  const location=selectedPointLocation();
  if(!pointEditor)return;
  pointEditor.hidden=!location;
  if(!location){
    if(pointCoordinateError)pointCoordinateError.textContent='';
    pointLatInput?.setAttribute('aria-invalid','false');
    pointLonInput?.setAttribute('aria-invalid','false');
    return;
  }
  const {point}=location;
  pointEditorTitle.textContent=`Point ${point.order}`;
  if(document.activeElement!==pointNameInput)pointNameInput.value=point.name;
  if(forceCoordinates||document.activeElement!==pointLatInput)pointLatInput.value=point.coordinates[1].toFixed(6);
  if(forceCoordinates||document.activeElement!==pointLonInput)pointLonInput.value=point.coordinates[0].toFixed(6);
  for(const swatch of pointSwatches?.querySelectorAll('.selected-color-swatch')||[]){
    const selected=pointDisplayColor(point,location.segment)===swatch.dataset.color;
    swatch.classList.toggle('selected',selected);
    swatch.setAttribute('aria-pressed',String(selected));
  }
}
pointNameInput?.addEventListener('input',()=>{
  const location=selectedPointLocation();
  if(!location)return;
  pushUndoTransaction(`point-name-${location.point.id}`,location.route);
  location.point.name=pointNameInput.value;
  persistRoutes();
  renderWaypointList();
  syncWaypointMarkers();
});
for(const eventName of ['change','blur'])pointNameInput?.addEventListener(eventName,()=>endUndoTransaction());
function coordinateNumber(input){const raw=input.value.trim().replaceAll('−','-');return raw?Number(raw):NaN}
function applySelectedPointCoordinates(){
  const location=selectedPointLocation();
  if(!location)return;
  const lat=coordinateNumber(pointLatInput),lon=coordinateNumber(pointLonInput);
  const invalid=!Number.isFinite(lat)||!Number.isFinite(lon)||Math.abs(lat)>90||Math.abs(lon)>180;
  pointLatInput.setAttribute('aria-invalid',String(invalid));
  pointLonInput.setAttribute('aria-invalid',String(invalid));
  if(invalid){
    pointCoordinateError.textContent=!Number.isFinite(lat)||!Number.isFinite(lon)?'Enter numeric latitude and longitude.':'Latitude must be −90…90 and longitude −180…180.';
    return;
  }
  pointCoordinateError.textContent='';
  moveRoutePoint(location.point.id,[lon,lat],location.route.id);
}
for(const input of [pointLatInput,pointLonInput]){
  input?.addEventListener('input',()=>{pointCoordinateError.textContent='';input.setAttribute('aria-invalid','false')});
  input?.addEventListener('keydown',event=>{
    if(event.key!=='Enter')return;
    event.preventDefault();
    applySelectedPointCoordinates();
  });
}
document.querySelector('#selected-point-apply')?.addEventListener('click',applySelectedPointCoordinates);
document.querySelector('#selected-point-copy')?.addEventListener('click',async()=>{
  const location=selectedPointLocation();
  if(!location)return;
  const text=`${location.point.coordinates[1].toFixed(6)}, ${location.point.coordinates[0].toFixed(6)}`;
  try{await navigator.clipboard.writeText(text);toastMessage('Coordinates copied')}catch{toastMessage(`Coordinates: ${text}`)}
});
document.querySelector('#selected-point-move')?.addEventListener('click',()=>{
  const location=selectedPointLocation();
  if(location)setPlacement('move',location.point.id);
});
document.querySelector('#selected-point-delete')?.addEventListener('click',()=>{
  const location=selectedPointLocation();
  if(location)deleteRoutePoint(location.point.id);
});
document.querySelector('#selected-point-close')?.addEventListener('click',()=>{
  const id=selectedPointId;
  clearPointSelection();
  if(id!==null)[...document.querySelectorAll('.waypoint-select')].find(button=>button.dataset.pointId===id)?.focus({preventScroll:true});
});
function styledLinesGeoJSON(lines){
  return{type:'FeatureCollection',features:(lines||[]).filter(line=>line.coordinates?.length>1).map(line=>({
    type:'Feature',properties:{color:line.color},geometry:{type:'LineString',coordinates:line.coordinates}
  }))};
}
function renderAllRouteLayers(){
  if(!map.getSource('pilot-network'))return;
  routes.forEach(route=>route.segments.forEach(segment=>{
    refreshLegLineColors(segment);
    for(const kind of ['network','direct']){
      const sourceId=`route-${route.id}-${segment.id}-${kind}`,layerId=`${sourceId}-line`,data=styledLinesGeoJSON(segment[kind]);
      if(map.getSource(sourceId))map.getSource(sourceId).setData(data);
      else{
        map.addSource(sourceId,{type:'geojson',data});
        map.addLayer({id:layerId,type:'line',source:sourceId,layout:{visibility:segment.hidden?'none':'visible'},paint:{
          'line-color':['get','color'],
          'line-width':kind==='network'?4:3.5,
          'line-opacity':kind==='network'?1:.95,
          ...(kind==='direct'?{'line-dasharray':[2.5,1.5]}:{})
        }});
      }
      if(map.getLayer(layerId))map.setLayoutProperty(layerId,'visibility',segment.hidden?'none':'visible');
    }
  }));
}
function restoreRouteLegs(legs) {
  if (!Array.isArray(legs)) return undefined;
  const valid=legs.every(leg => ['network', 'direct'].includes(leg?.type)
    && Array.isArray(leg.coordinates) && leg.coordinates.length >= 2
    && leg.coordinates.every(validCoordinate));
  if(!valid)return undefined;
  return legs.map(leg=>{
    const copy={...leg,coordinates:copyLegCoordinates(leg.coordinates),routingMode:normalizeRoutingMode(leg.routingMode)};
    if(Array.isArray(leg.parts))copy.parts=leg.parts.filter(part=>Array.isArray(part?.coordinates)&&part.coordinates.length>=2&&part.coordinates.every(validCoordinate)).map(part=>({...part,coordinates:copyLegCoordinates(part.coordinates)}));
    return copy;
  });
}
function modeForLeg(segment,from,to,fallback){return normalizeRoutingMode(segment.draftLegModes?.[legKey(from,to)]??fallback)}
function routeLegWithMode(start,end,data,mode){
  if(mode==='line')return{type:'direct',coordinates:[[...start],[...end]],routingMode:'line'};
  return{...TrailRouting.routeLeg(start,end,data),routingMode:'magnet'};
}
function addStyledLine(segment,kind,coordinates,legIndex){
  if(coordinates.length<2||coordinates.every(coordinate=>sameCoordinate(coordinate,coordinates[0])))return;
  segment[kind].push({coordinates:coordinates.map(coordinate=>[...coordinate]),legIndex,color:incomingLegColor(segment,legIndex)});
}

function recomputeAllRoutes() {
  for (const route of routes) {
    let routeOffset = 0;
    route.totalDistance = 0;
    route.totalGain = 0;
    route.totalLoss = 0;
    for (const segment of route.segments) {
      const points = segment.points.map(point => point.coordinates);
      const pilot = regions.find(region => {
        const [south, west, north, east] = region.bbox;
        return points.some(([lon, lat]) => lon >= west && lon <= east && lat >= south && lat <= north);
      });
      const data = routingGraphs.get(pilot?.id);
      const pointKey = JSON.stringify(points);
      if (segment.pointKey !== pointKey || segment.networkData !== data) {
        const isFirstRestore=segment.pointKey===undefined&&segment.savedElevation&&segment.profile?.status==='ready';
        if(!isFirstRestore){segment.savedElevation=undefined;segment.profile=undefined}
        const saved = segment.savedLegs;
        const matchesSaved = !data && saved?.length === points.length - 1 && saved.every((leg, i) =>
          sameCoordinate(leg.coordinates[0], points[i]) &&
          sameCoordinate(leg.coordinates.at(-1), points[i + 1]));
        const legs = matchesSaved ? saved.map((leg,index)=>({...leg,routingMode:modeForLeg(segment,segment.points[index],segment.points[index+1],leg.routingMode)})) : points.slice(1).map((point, index) =>
          routeLegWithMode(points[index], point, data, modeForLeg(segment, segment.points[index], segment.points[index+1])));
        segment.legs = legs;
        // Locally routed legs keep requested endpoints for profiles/export. Only the snapped portion is solid;
        // endpoint connectors and user-selected straight-line legs remain dashed.
        segment.network=[];
        segment.direct=[];
        legs.forEach((leg,legIndex)=>{
          if(leg.type==='network'){
            const networkCoordinates=data&&!matchesSaved?leg.coordinates.slice(1,-1):leg.coordinates;
            addStyledLine(segment,'network',networkCoordinates,legIndex);
            if(data&&!matchesSaved){
              addStyledLine(segment,'direct',leg.coordinates.slice(0,2),legIndex);
              addStyledLine(segment,'direct',leg.coordinates.slice(-2),legIndex);
            }
          }else addStyledLine(segment,'direct',leg.coordinates,legIndex);
        });
        segment.geometry = legs.flatMap((leg,index)=>index?leg.coordinates.slice(1):leg.coordinates).map(coordinate=>[...coordinate]);
        if(!segment.geometry.length&&points.length)segment.geometry=points.map(coordinate=>[...coordinate]);
        segment.distance = legs.reduce((distance, leg) => distance + routeLength(leg.coordinates), 0);
        segment.savedLegs = undefined;
        segment.pointKey = pointKey;
        segment.networkData = data;
        if(!isFirstRestore)requestElevation(route, segment, routeOffset);
      }
      // Every routable segment must have a profile, even when its geometry was
      // restored from storage or its point key did not change during this pass.
      if (points.length > 1 && !segment.profile) requestElevation(route, segment, routeOffset);
      segment.distance ??= (segment.legs||[]).reduce((distance, leg) => distance + routeLength(leg.coordinates), 0);
      routeOffset += segment.distance;
      route.totalDistance += segment.distance;
      route.totalGain += segment.profile?.stats?.gain||0;
      route.totalLoss += segment.profile?.stats?.loss||0;
    }
    route.distance = route.totalDistance;
  }
  persistRoutes();
  renderAllRouteLayers();
  const route = activeRoute();
  const directLegs=route.segments.flatMap(segment=>segment.legs||[]).filter(leg=>leg.type==='direct');
  const hasUserLines=directLegs.some(leg=>leg.routingMode==='line');
  const hasUnsnapped=directLegs.some(leg=>leg.routingMode!=='line');
  const readyCopy=hasUserLines&&hasUnsnapped?'Straight and unsnapped legs are dashed':hasUserLines?'Straight-line legs are dashed':hasUnsnapped?'Unsnapped legs are dashed':'Trail network ready';
  document.querySelector('#route-state').textContent =
    routingGraphs.has(selectedRegion?.id) ? readyCopy : routingRequests.has(selectedRegion?.id) ? 'Loading trail network…' : 'Trail network unavailable';
  document.getElementById('clear-route').disabled=!routePoints.length;
  updateUndoState();
  renderRouteStats();
}
function syncRoutingModeControl(){
  const button=document.querySelector('#routing-mode');
  if(!button)return;
  const label=routingMode==='magnet'?'Magnet':'Line';
  button.textContent=label;
  button.setAttribute('aria-label',`Routing mode: ${label}`);
  button.setAttribute('aria-pressed',String(routingMode==='magnet'));
  button.title=`Routing mode: ${label} · applies to the next leg only`;
}
document.querySelector('#routing-mode')?.addEventListener('click',()=>{
  routingMode=routingMode==='magnet'?'line':'magnet';
  syncRoutingModeControl();
  renderWaypointList();
});
syncRoutingModeControl();
document.querySelector('#add-waypoint').onclick=()=>setPlacement(placementMode==='add'?null:'add');
document.querySelector('#cancel-placement').onclick=()=>setPlacement(null);
function updateRoute() { recomputeAllRoutes(); }
function formatDistance(km){return unitSystem==='imperial'?`${(km*0.621371).toFixed(1)} mi`:`${km.toFixed(1)} km`}
function formatElevation(m){return unitSystem==='imperial'?`${Math.round(m*3.28084)} ft`:`${Math.round(m)} m`}
function routeLength(points){let d=0;for(let i=1;i<points.length;i++){const a=points[i-1],b=points[i],rad=Math.PI/180,lat1=a[1]*rad,lat2=b[1]*rad,dl=(b[1]-a[1])*rad,dlo=(b[0]-a[0])*rad,h=Math.sin(dl/2)**2+Math.cos(lat1)*Math.cos(lat2)*Math.sin(dlo/2)**2;d+=6371*2*Math.atan2(Math.sqrt(h),Math.sqrt(1-h))}return d}
function clearRoute() {
  if(!routePoints.length)return;
  pushUndoSnapshot(activeRoute());
  setPlacement(null);
  selectedPointId=null;
  routePoints = [];
  const segment=activeSegment();
  segment.points = routePoints;
  segment.draftLegModes={};
  renumberPointOrders();
  syncWaypointMarkers();
  renderWaypointList();
  renderSelectedPointEditor();
  updateRoute();
}

document.querySelector('#undo-route').onclick=undoActiveRouteEdit;
document.querySelector('#clear-route').onclick=clearRoute;
document.querySelector('#units').addEventListener('change', event => {
  unitSystem = event.target.value === 'metric' ? 'metric' : 'imperial';
  try { localStorage.setItem('trailmap.terrainLab.units', unitSystem); } catch {}
  scaleControl.setUnit(unitSystem);
  renderRouteStats();
});
function sameCoordinate(a, b) {
  return !!a && !!b && Math.abs(a[0] - b[0]) < 1e-8 && Math.abs(a[1] - b[1]) < 1e-8;
}

function validCoordinate(coordinate) {
  return Array.isArray(coordinate) && coordinate.length === 2 &&
    coordinate.every(Number.isFinite) && Math.abs(coordinate[0]) <= 180 && Math.abs(coordinate[1]) <= 90;
}

function routeSamplePoints(legs, count) {
  const segments = [];
  let total = 0;
  for (const {coordinates} of legs) {
    for (let index = 1; index < coordinates.length; index++) {
      const a = coordinates[index - 1], b = coordinates[index];
      const length = routeLength([a, b]) * 1000;
      if (!length) continue;
      segments.push({a, b, start: total, length});
      total += length;
    }
  }
  if (!segments.length) return [];
  let index = 0;
  return Array.from({length: count}, (_, sampleIndex) => {
    const distance = total * sampleIndex / (count - 1);
    while (index < segments.length - 1 && distance > segments[index].start + segments[index].length) index++;
    const {a, b, start, length} = segments[index];
    const fraction = Math.max(0, Math.min(1, (distance - start) / length));
    const longitudeDelta = ((b[0] - a[0] + 540) % 360) - 180;
    const longitude = ((a[0] + longitudeDelta * fraction + 540) % 360) - 180;
    return {distance, coordinate: [longitude, a[1] + (b[1] - a[1]) * fraction], elevation: null};
  });
}

function coordinateSampleAtDistance(legs, distance) {
  let offset = 0;
  for (const leg of legs) for (let i = 1; i < leg.coordinates.length; i++) {
    const a = leg.coordinates[i-1], b = leg.coordinates[i], length = routeLength([a,b]) * 1000;
    if (length && distance <= offset + length + 1e-6) return {distance, coordinate: TrailElevation.interpolate(a,b,Math.min(1,(distance-offset)/length)), elevation:null};
    offset += length;
  }
  return null;
}

function summarizeElevation(samples) {
  let gain = 0, loss = 0, adjacent = 0;
  for (let index = 1; index < samples.length; index++) {
    const a = samples[index - 1].elevation, b = samples[index].elevation;
    if (!Number.isFinite(a) || !Number.isFinite(b)) continue;
    adjacent++;
    gain += Math.max(0, b - a);
    loss += Math.max(0, a - b);
  }
  return adjacent ? {gain, loss} : null;
}

const elevationTimers = new WeakMap();
const pointElevationCache = new Map();
try { for (const [key, value] of JSON.parse(localStorage.getItem('trailmap.terrainLab.elevationPoints.v1') || '[]')) {
  if (Number.isFinite(value)) pointElevationCache.set(key, value);
} } catch {}
const remoteRouteSamples = TrailElevation.createSampler(fetchRouteSamples, {
  cache: pointElevationCache,
  onCache(cache) { try { localStorage.setItem('trailmap.terrainLab.elevationPoints.v1', JSON.stringify([...cache])); } catch {} }
});
const localTerrainBounds = [-120.334, 38.808, -120.036, 39.052];
let localTerrainAvailable;
async function cachedRouteSamples(samples) {
  const localHost = ['localhost', '127.0.0.1'].includes(location.hostname);
  const [west, south, east, north] = localTerrainBounds;
  if (localHost && localTerrainAvailable !== false && samples.every(({coordinate: [x,y]}) =>
    x >= west && x <= east && y >= south && y <= north)) {
    const response = await fetch('/api/v1/elevation-samples', {
      method: 'POST', headers: {'Content-Type':'application/json'},
      body: JSON.stringify(samples.map(sample => sample.coordinate)), signal: AbortSignal.timeout(4000)
    });
    if (response.status === 404 || response.status === 501) localTerrainAvailable = false;
    else {
      if (!response.ok) throw new Error('Local elevation is unavailable');
      const values = await response.json();
      if (!Array.isArray(values) || values.length !== samples.length) throw new Error('Invalid elevation response');
      localTerrainAvailable = true;
      return samples.map((sample, index) => ({...sample, elevation: values[index]}));
    }
  }
  return remoteRouteSamples(samples);
}
const elevationRequests = new Map();

async function fetchRouteSamples(samples) {
  const params = new URLSearchParams({
    geometry: JSON.stringify({points: samples.map(sample => sample.coordinate), spatialReference: {wkid: 4326}}),
    geometryType: 'esriGeometryMultipoint',
    returnFirstValueOnly: 'true',
    interpolation: 'RSP_BilinearInterpolation',
    f: 'json'
  });
  const response = await fetch('https://elevation.nationalmap.gov/arcgis/rest/services/3DEPElevation/ImageServer/getSamples', {
    method: 'POST', body: params,
    signal: AbortSignal.timeout(18000)
  });
  if (!response.ok) throw new Error('3DEP request failed');
  const data = await response.json();
  if (!Array.isArray(data.samples)) throw new Error(data.error?.message || '3DEP profile unavailable');
  const result = samples.map(sample => ({...sample}));
  for (const sample of data.samples) {
    const slot = result[sample.locationId];
    const value = sample.value?.toString().trim();
    const elevation = value ? Number(value) : NaN;
    if (!slot || !Number.isFinite(elevation) ||
        !sameCoordinate(slot.coordinate, [sample.location?.x, sample.location?.y])) continue;
    slot.elevation = elevation;
  }
  return result;
}

function requestElevation(route, segment, distanceOffset=0) {
  if(segment.savedElevation&&segment.profile?.status==='ready')return;
  const samples = [];
  let offset = 0;
  const spacing = 75 * Math.max(1, 2 ** Math.ceil(Math.log2(Math.max(1, segment.distance * 1000 / (75 * 180)))));
  for (const [legIndex, leg] of (segment.legs || []).entries()) {
    const length = routeLength(leg.coordinates) * 1000;
    const count = Math.max(2, Math.ceil(length / spacing) + 1);
    // Stable spacing keeps earlier sample positions reusable when appending a leg.
    for (let i = 0; i < count; i++) {
      const d = Math.min(length, i * spacing);
      const sample = coordinateSampleAtDistance([leg], d);
      if (sample && (!samples.length || offset + d > samples.at(-1).distance)) samples.push({...sample, distance: offset + d, legIndex});
    }
    offset += length;
  }
  if (!samples.length) {
    clearTimeout(elevationTimers.get(segment));
    segment.profile = undefined;
    return;
  }
  const key = '3dep-multipoint-v2:' + JSON.stringify(samples.map(sample =>
    [sample.distance, ...sample.coordinate].map(value => Number(value.toFixed(6)))));
  if (segment.profile?.key === key && segment.profile.status !== 'unavailable') return;
  const cached = elevationCache.get(key);
  if (cached) {
    segment.profile = {key, samples: cached, stats: summarizeElevation(cached), status: 'ready'};
    return;
  }
  clearTimeout(elevationTimers.get(segment));
  const profile = segment.profile = {key, status: 'loading'};
  elevationTimers.set(segment, setTimeout(() => {
    if (segment.profile !== profile || !routes.includes(route)) return;
  if (!elevationRequests.has(key)) {
    const request = cachedRouteSamples(samples).then(result => {
      if (result.some(sample => Number.isFinite(sample.elevation))) {
        elevationCache.set(key, result);
        while (elevationCache.size > 16) elevationCache.delete(elevationCache.keys().next().value);
        try { localStorage.setItem('trailmap.terrainLab.elevationCache', JSON.stringify([...elevationCache])); } catch {}
      }
      return result;
    }).finally(() => elevationRequests.delete(key));
    elevationRequests.set(key, request);
  }
  elevationRequests.get(key).then(result => {
    if (segment.profile !== profile || !routes.includes(route)) return;
    const hasData = result.some(sample => Number.isFinite(sample.elevation));
    Object.assign(profile, {samples: result, stats: summarizeElevation(result), status: hasData ? 'ready' : 'unavailable'});
    route.totalGain = route.segments.reduce((sum,item)=>sum+(item.profile?.stats?.gain||0),0);
    route.totalLoss = route.segments.reduce((sum,item)=>sum+(item.profile?.stats?.loss||0),0);
    persistRoutes();
    renderRouteStats();
  }).catch(error => {
    if (segment.profile !== profile || !routes.includes(route)) return;
    profile.status = 'unavailable';
    console.warn('3DEP profile request failed', error);
    persistRoutes();
    renderRouteStats();
  });
  }, 200));
}

function profileStatus(profile) {
  if (profile?.status === 'loading') return 'Sampling elevation…';
  if (profile?.status === 'unavailable') return 'Elevation unavailable';
  if (profile?.samples?.some(sample => !Number.isFinite(sample.elevation))) return 'Partial elevation';
  return '';
}

function renderRouteStats() {
  for (const row of document.querySelectorAll('[data-route-summary]')) {
    const route = routes.find(item => item.id === row.dataset.routeSummary);
    if (!route?.distance) {
      row.textContent = 'Add points to measure this route';
      continue;
    }
    const profiles=route.segments.map(segment=>segment.profile).filter(Boolean);
    const parts = [formatDistance(route.distance)];
    if (profiles.some(profile=>profile.stats)) parts.push('+' + formatElevation(route.totalGain||0) + ' gain');
    if (profiles.some(profileStatus)) parts.push(profiles.map(profileStatus).find(Boolean));
    row.textContent = parts.join(' · ');
  }
  const active = activeRoute();
  document.querySelector('#distance').textContent = active.distance ? formatDistance(active.distance) : '—';
  const hasStats=active.segments.some(segment=>segment.profile?.stats);
  document.querySelector('#gain').textContent = hasStats
    ? '+' + formatElevation(active.totalGain||0) + ' / −' + formatElevation(active.totalLoss||0)
    : '—';
  const allSegments=routes.flatMap(route=>route.segments);
  const note = allSegments.some(segment => segment.profile?.status === 'loading') ? 'Sampling USGS 3DEP…' :
    allSegments.some(segment => segment.profile?.samples?.some(sample => Number.isFinite(sample.elevation))) ? 'USGS 3DEP' :
    allSegments.some(segment => segment.profile?.status === 'unavailable') ? 'Elevation unavailable' : 'Add route points';
  document.querySelector('#elevation-note').textContent = note;
  const retry = document.querySelector('#retry-elevation');
  retry.hidden = !allSegments.some(segment => segment.profile?.status === 'unavailable');
  drawProfile();
}

document.querySelector('#retry-elevation').onclick = () => {
  for (const route of routes) {let offset=0;for(const segment of route.segments){if(segment.profile?.status==='unavailable')requestElevation(route,segment,offset);offset+=segment.distance||0}}
  renderRouteStats();
};

function downloadText(filename,mime,content){const blob=new Blob([content],{type:mime}),url=URL.createObjectURL(blob),link=document.createElement('a');link.href=url;link.download=filename;link.click();setTimeout(()=>URL.revokeObjectURL(url),1000)}
function segmentGeometry(segment){const calculated=(segment.legs||[]).flatMap((leg,index)=>index?leg.coordinates.slice(1):leg.coordinates);return(calculated.length?calculated:segment.geometry?.length?segment.geometry:segment.points.map(point=>point.coordinates)).map(coordinates=>[...coordinates])}
function routeInterchangeLegParts(leg){
  const coordinates=leg.coordinates||[];
  if(leg.type!=='network')return[{kind:'direct',coordinates:copyLegCoordinates(coordinates)}];
  const parts=[],network=coordinates.slice(1,-1);
  const first=coordinates.slice(0,2),last=coordinates.slice(-2);
  if(first.length===2&&!sameCoordinate(first[0],first[1]))parts.push({kind:'connector',coordinates:copyLegCoordinates(first)});
  if(network.length>1)parts.push({kind:'network',coordinates:copyLegCoordinates(network)});
  if(last.length===2&&!sameCoordinate(last[0],last[1]))parts.push({kind:'connector',coordinates:copyLegCoordinates(last)});
  return parts.length?parts:[{kind:'network',coordinates:copyLegCoordinates(coordinates)}];
}
function routeInterchangeLeg(leg){
  return{
    coordinates:copyLegCoordinates(leg.coordinates||[]),
    followsTrail:leg.type==='network',
    routingMode:normalizeRoutingMode(leg.routingMode),
    parts:routeInterchangeLegParts(leg)
  };
}
function routeInterchange(route){return{format:'trailmap-route',version:1,route:{id:route.id,name:route.name,segments:route.segments.map(segment=>({id:segment.id,name:segment.name,color:segment.color,points:segment.points.map(({id,name,order,coordinates,color})=>({id,name,order,coordinates:[...coordinates],color})),draftLegModes:{...(segment.draftLegModes||{})},localLegs:(segment.legs||[]).map(routeInterchangeLeg),geometry:segmentGeometry(segment),elevation:{samples:(segment.profile?.samples||[]).map(sample=>({distanceMeters:Math.round(sample.distance*1000)/1000,elevationMeters:Number.isFinite(sample.elevation)?Math.round(sample.elevation*1000)/1000:null,coordinates:sample.coordinate? [...sample.coordinate]:undefined})),gainMeters:segment.profile?.stats?.gain??null,lossMeters:segment.profile?.stats?.loss??null,distanceMeters:Math.round((segment.distance||0)*1000)/1000},visible:!segment.hidden})),pins:pins.map(pin=>({id:pin.id,name:pin.name||pinIcons.get(pin.icon)[1],icon:pin.icon,coordinates:[...pin.coordinate]}))}}}
const safeFileName=value=>value.replace(/[^a-z0-9_-]+/gi,'-').replace(/^-|-$/g,'')||'trailmap-route';
document.querySelector('#export-route-json').onclick=()=>{const route=activeRoute();downloadText(`${safeFileName(route.name)}.trailmap-route.json`,'application/json',JSON.stringify(routeInterchange(route),null,2));toastMessage('TrailMap route export saved')};
document.querySelector('#export-route-gpx').onclick=()=>{const route=activeRoute(),escape=value=>String(value).replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');const controlPoints=route.segments.flatMap(segment=>segment.points.map(point=>`<wpt lat="${point.coordinates[1]}" lon="${point.coordinates[0]}"><name>${escape(point.name||`Point ${point.order}`)}</name><desc>${escape(route.name)} · Route control point ${point.order}</desc><type>TrailMap route point</type></wpt>`)).join('');const tracks=route.segments.map(segment=>{const geometry=segmentGeometry(segment);let distance=0;const points=geometry.map((coordinate,index)=>{if(index)distance+=routeLength([geometry[index-1],coordinate])*1000;const sample=segment.profile?.samples?sampleAtDistance(segment.profile.samples,distance):null;return{coordinate,elevation:sample?.elevation}});return`<trk><name>${escape(route.name)}</name><extensions><trailmap:color>${segment.color}</trailmap:color></extensions><trkseg>${points.map(point=>`<trkpt lat="${point.coordinate[1]}" lon="${point.coordinate[0]}">${Number.isFinite(point.elevation)?`<ele>${point.elevation}</ele>`:''}</trkpt>`).join('')}</trkseg></trk>`}).join('');const pinWaypoints=pins.map(pin=>`<wpt lat="${pin.coordinate[1]}" lon="${pin.coordinate[0]}"><name>${escape(pin.name||pinIcons.get(pin.icon)[1])}</name><sym>${escape(pin.icon)}</sym><type>TrailMap map pin</type></wpt>`).join('');const xml=`<?xml version="1.0" encoding="UTF-8"?><gpx version="1.1" creator="TrailMap" xmlns="http://www.topografix.com/GPX/1/1" xmlns:trailmap="https://trailmap.local/schema/1"><metadata><name>${escape(route.name)}</name></metadata>${controlPoints}${pinWaypoints}${tracks}</gpx>`;downloadText(`${safeFileName(route.name)}.gpx`,'application/gpx+xml',xml);toastMessage('GPX track export saved')};

const sampleAtDistance = TrailElevation.sampleAtDistance;
function profileLegIndexAtDistance(segment,distance){
  let offset=0;
  const legs=segment.legs||[];
  for(let index=0;index<legs.length;index++){
    const length=routeLength(legs[index].coordinates)*1000;
    if(distance<=offset+length+1e-6)return index;
    offset+=length;
  }
  return Math.max(0,legs.length-1);
}

function drawProfile() {
  const canvas = document.querySelector('#profile'), ctx = canvas.getContext('2d');
  const readout = document.querySelector('#profile-readout');
  const width = canvas.clientWidth || 280, height = canvas.clientHeight || 132;
  const ratio = window.devicePixelRatio || 1;
  const pixelWidth = Math.round(width * ratio), pixelHeight = Math.round(height * ratio);
  if (canvas.width !== pixelWidth) canvas.width = pixelWidth;
  if (canvas.height !== pixelHeight) canvas.height = pixelHeight;
  ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
  ctx.clearRect(0, 0, width, height);
  const left = 49, right = width - 17, top = 10, bottom = height - 24;
  const plotW = Math.max(1, right - left), plotH = Math.max(1, bottom - top);
  const series = routes.map(route => ({route, segments: route.segments
    .filter(segment => !segment.hidden && segment.profile?.samples?.some(sample => Number.isFinite(sample.elevation)))
    .map(segment => ({segment, offset: route.segments.slice(0, route.segments.indexOf(segment))
      .reduce((sum, previous) => sum + (previous.distance || 0) * 1000, 0)}))}))
    .filter(item => item.segments.length);
  const maxDistance = Math.max(1, ...routes.map(route => (route.totalDistance || route.distance || 0) * 1000),
    ...series.flatMap(({segments}) => segments.map(({segment, offset}) =>
      offset + segment.profile.samples.at(-1).distance)));
  const values = series.flatMap(({segments}) => segments.flatMap(({segment}) => segment.profile.samples
    .filter(sample => Number.isFinite(sample.elevation)).map(sample => sample.elevation)));
  const min = values.length ? Math.min(...values) : 0;
  const max = values.length ? Math.max(...values) : 1;
  const padding = Math.max((max - min) * .08, 5);
  const low = min - padding, high = max + padding;
  const xAt = distance => left + plotW * distance / maxDistance;
  const yAt = elevation => bottom - (elevation - low) / (high - low) * plotH;
  ctx.font = '10px system-ui';
  ctx.lineWidth = 1;
  ctx.fillStyle = '#c5c6c8';
  ctx.strokeStyle = '#484a4e';
  ctx.textAlign = 'right';
  ctx.textBaseline = 'middle';
  if (series.length) for (let tick = 0; tick <= 4; tick++) {
    const elevation = high - (high - low) * tick / 4;
    const y = yAt(elevation);
    ctx.beginPath();
    ctx.moveTo(left, y);
    ctx.lineTo(right, y);
    ctx.stroke();
    const display = unitSystem === 'imperial' ? elevation * 3.28084 : elevation;
    ctx.fillText(Math.round(display).toLocaleString(), left - 5, y);
  }
  ctx.strokeStyle = '#85888a';
  ctx.beginPath();
  ctx.moveTo(left, top);
  ctx.lineTo(left, bottom);
  ctx.lineTo(right, bottom);
  ctx.stroke();

  if (series.length) {
    ctx.textBaseline = 'top';
    for (const fraction of [0, .5, 1]) {
      ctx.textAlign = fraction === 0 ? 'left' : fraction === 1 ? 'right' : 'center';
      ctx.fillText(formatDistance(fraction * maxDistance / 1000), xAt(fraction * maxDistance), bottom + 5);
    }
    for (const {route,segments} of [...series].sort((a, b) => Number(a.route.id === activeRouteId) - Number(b.route.id === activeRouteId))) {
      for (const {segment,offset} of segments) {
        ctx.lineWidth = route.id === activeRouteId ? 3 : 2;
        ctx.lineCap = 'round';
        let previous = null;
        for (const sample of segment.profile.samples) {
          if (!Number.isFinite(sample.elevation)) { previous = null; continue; }
          const x = xAt(offset + sample.distance), y = yAt(sample.elevation);
          if (previous) {
            const legIndex = Number.isInteger(sample.legIndex) ? sample.legIndex :
              Number.isInteger(previous.legIndex) ? previous.legIndex : profileLegIndexAtDistance(segment, sample.distance);
            ctx.strokeStyle = incomingLegColor(segment, legIndex);
            ctx.beginPath();
            ctx.moveTo(previous.x, previous.y);
            ctx.lineTo(x, y);
            ctx.stroke();
          }
          previous = {x, y, legIndex: sample.legIndex};
        }
      }
    }
  } else {
    ctx.textAlign = 'center';
    ctx.fillText('No elevation profiles yet', (left + right) / 2, top + plotH / 2);
  }
  readout.replaceChildren();
  const distance = profileHoverDistance;
  let markerPoint = null;
  if (series.length && distance !== null && distance <= maxDistance) {
    const x = xAt(distance);
    ctx.strokeStyle = '#f2f2ef';
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(x, top);
    ctx.lineTo(x, bottom);
    ctx.stroke();
    const hit = TrailElevation.profileHit(activeRoute(), distance);
    if (hit) {
      const {segment, sample} = hit;
      const hitLegIndex=Number.isInteger(sample.legIndex)?sample.legIndex:profileLegIndexAtDistance(segment,sample.distance);
      ctx.fillStyle = incomingLegColor(segment,hitLegIndex);
      ctx.beginPath();
      ctx.arc(x, yAt(sample.elevation), 4, 0, 2 * Math.PI);
      ctx.fill();
      const value = document.createElement('span');
      value.textContent = activeRoute().name + ' · ' + formatElevation(sample.elevation);
      readout.append(value);
      markerPoint = sample.coordinate;
      // Older imported profiles may not carry sample coordinates.
      if (!markerPoint) {
        const geometrySamples = routeSamplePoints(segment.legs || [{coordinates: segment.geometry || []}], 180);
        markerPoint = sampleAtDistance(geometrySamples.map(point => ({...point, elevation: 0})), sample.distance)?.coordinate;
      }
    }
    if (readout.childNodes.length) readout.prepend(formatDistance(distance / 1000));
  }
  if (markerPoint) {
    if (!profileCursorMarker) profileCursorMarker = new maplibregl.Marker({color:'#f1ede7'}).setLngLat(markerPoint).addTo(map);
    else profileCursorMarker.setLngLat(markerPoint);
  } else {
    profileCursorMarker?.remove();
    profileCursorMarker = null;
  }
  function clearReadout() {
    if (profileHoverDistance === null) return;
    profileHoverDistance = null;
    drawProfile();
  }
  canvas.onpointermove = event => {
    if (!series.length) return;
    const fraction = (event.clientX - canvas.getBoundingClientRect().left - left) / plotW;
    profileHoverDistance = Math.max(0, Math.min(1, fraction)) * maxDistance;
    drawProfile();
  };
  canvas.onpointerleave = canvas.onblur = clearReadout;
  canvas.onkeydown = event => {
    if (!series.length || !['ArrowLeft', 'ArrowRight', 'Escape'].includes(event.key)) return;
    if (event.key === 'Escape') return clearReadout();
    event.preventDefault();
    const step = maxDistance / 50 * (event.key === 'ArrowRight' ? 1 : -1);
    profileHoverDistance = Math.max(0, Math.min(maxDistance, (profileHoverDistance ?? 0) + step));
    drawProfile();
  };
}
window.addEventListener('resize',()=>{drawProfile();map.resize()});
document.querySelector('#zoom-in').onclick=()=>map.zoomIn();document.querySelector('#zoom-out').onclick=()=>map.zoomOut();document.querySelector('#north-up').onclick=()=>map.resetNorth();document.querySelector('#locate-btn').onclick=()=>selectRegion(regions[0],regionList.querySelector('.region-card'));
function pdfAscii(value){return String(value).normalize('NFKD').replace(/[^\x20-\x7E]/g,' ').replaceAll('\\','\\\\').replaceAll('(','\\(').replaceAll(')','\\)')}
function joinBytes(chunks){const size=chunks.reduce((n,c)=>n+c.length,0),result=new Uint8Array(size);let offset=0;for(const chunk of chunks){result.set(chunk,offset);offset+=chunk.length}return result}
function buildGeoPdf(jpeg,width,height,orientation,controlPoints,title){const pageW=orientation==='portrait'?612:792,pageH=orientation==='portrait'?792:612,margin=30,header=48,footer=37,availW=pageW-margin*2,availH=pageH-header-footer,scale=Math.min(availW/width,availH/height),imgW=width*scale,imgH=height*scale,x=(pageW-imgW)/2,y=footer+(availH-imgH)/2,box=[x,y,x+imgW,y+imgH],lpts=[0,0,1,0,0,1,1,1],gpts=controlPoints.flatMap(p=>[p.lat,p.lon]),wkt='GEOGCS["WGS 84",DATUM["WGS_1984",SPHEROID["WGS 84",6378137,298.257223563]],PRIMEM["Greenwich",0],UNIT["degree",0.0174532925199433]]';const content=`q 1 1 1 rg 0 0 ${pageW} ${pageH} re f Q\nq\n${imgW.toFixed(4)} 0 0 ${imgH.toFixed(4)} ${x.toFixed(4)} ${y.toFixed(4)} cm\n/MapImage Do\nQ\nBT /F1 16 Tf ${margin} ${pageH-28} Td (${pdfAscii(title)}) Tj ET\nBT /F1 8 Tf ${margin} ${pageH-42} Td (Selected map area - visible layers, route lines and map pins) Tj ET\nBT /F1 8 Tf ${margin} 20 Td (USGS The National Map; OpenStreetMap contributors; PAD-US where visible) Tj ET\nBT /F1 8 Tf ${pageW-180} 20 Td (WGS 84 geographic reference) Tj ET\n`,objects=[];objects[1]='<< /Type /Catalog /Pages 2 0 R >>';objects[2]='<< /Type /Pages /Kids [3 0 R] /Count 1 >>';objects[3]=`<< /Type /Page /Parent 2 0 R /MediaBox [0 0 ${pageW} ${pageH}] /Resources << /XObject << /MapImage 5 0 R >> /Font << /F1 6 0 R >> >> /Contents 4 0 R /VP [<< /Type /Viewport /BBox [${box.join(' ')}] /Measure << /Type /Measure /Subtype /GEO /Bounds [0 0 1 0 0 1 1 1] /LPTS [${lpts.join(' ')}] /GPTS [${gpts.map(v=>Number(v).toFixed(9)).join(' ')}] /GCS << /Type /GEOGCS /WKT (${wkt}) >> >> >>] >>`;const contentBytes=new TextEncoder().encode(content);objects[4]=joinBytes([new TextEncoder().encode(`<< /Length ${contentBytes.length} >>\nstream\n`),contentBytes,new TextEncoder().encode('endstream')]);objects[5]=joinBytes([new TextEncoder().encode(`<< /Type /XObject /Subtype /Image /Width ${width} /Height ${height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length ${jpeg.length} >>\nstream\n`),jpeg,new TextEncoder().encode('\nendstream')]);objects[6]='<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>';const enc=new TextEncoder(),chunks=[enc.encode('%PDF-1.7\n%TrailMap\n')],offsets=[0];let cursor=chunks[0].length;for(let i=1;i<objects.length;i++){offsets[i]=cursor;const parts=[enc.encode(`${i} 0 obj\n`),typeof objects[i]==='string'?enc.encode(objects[i]):objects[i],enc.encode('\nendobj\n')];for(const part of parts){chunks.push(part);cursor+=part.length}}const xref=cursor,rows=['0000000000 65535 f '];for(let i=1;i<objects.length;i++)rows.push(`${String(offsets[i]).padStart(10,'0')} 00000 n `);chunks.push(enc.encode(`xref\n0 ${objects.length}\n${rows.join('\n')}\ntrailer\n<< /Size ${objects.length} /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF`));return joinBytes(chunks)}
const exportOverlay = document.querySelector('#print-overlay');
const exportFrame = document.querySelector('#export-frame');
const exportStatus = document.querySelector('#export-status');
const exportDownload = document.querySelector('#download-geopdf');
const cancelExport = document.querySelector('#cancel-print');
let exportRect, exportDrag, exportOpener;

function exportLimits() {
  const inset = 16;
  return {
    left: inset,
    top: exportOverlay.querySelector('header').offsetHeight + inset,
    right: exportOverlay.clientWidth - inset,
    bottom: exportOverlay.clientHeight - exportOverlay.querySelector('footer').offsetHeight - inset
  };
}

function setExportRect(rect, edge = 'move', dx = 0, dy = 0) {
  const limits = exportLimits();
  const spaceX = limits.right - limits.left;
  const spaceY = limits.bottom - limits.top;
  if (spaceX < 1 || spaceY < 1) return;
  const clamp = (n, lower, upper) => Math.max(lower, Math.min(n, upper));
  let width = clamp(rect.width, Math.min(60, spaceX), spaceX);
  let height = clamp(rect.height, Math.min(48, spaceY), spaceY);
  let x = clamp(rect.x, limits.left, limits.right - width);
  let y = clamp(rect.y, limits.top, limits.bottom - height);
  if (edge === 'move') {
    x = clamp(x + dx, limits.left, limits.right - width);
    y = clamp(y + dy, limits.top, limits.bottom - height);
  } else {
    if (edge.endsWith('w')) {
      const right = x + width;
      x = clamp(x + dx, limits.left, right - Math.min(60, spaceX));
      width = right - x;
    } else {
      width = clamp(width + dx, Math.min(60, spaceX), limits.right - x);
    }
    if (edge.startsWith('n')) {
      const bottom = y + height;
      y = clamp(y + dy, limits.top, bottom - Math.min(48, spaceY));
      height = bottom - y;
    } else {
      height = clamp(height + dy, Math.min(48, spaceY), limits.bottom - y);
    }
  }
  exportRect = {x, y, width, height};
  Object.assign(exportFrame.style, {
    left: x + 'px', top: y + 'px', width: width + 'px', height: height + 'px'
  });
}

function openExportArea(event) {
  if (!exportOverlay.classList.contains('hidden')) return;
  exitLab3D();
  exportOpener = event.currentTarget;
  setPlacement(null);
  setProbe(false);
  map.stop();
  map.jumpTo({bearing: 0, pitch: 0});
  exportOverlay.classList.remove('hidden');
  exportStatus.textContent = '';
  const {left, top, right, bottom} = exportLimits();
  setExportRect(exportRect || {
    x: left + (right - left) * .15,
    y: top + (bottom - top) * .14,
    width: (right - left) * .70,
    height: (bottom - top) * .72
  });
  exportFrame.querySelector('.export-move').focus({preventScroll: true});
}

function closeExportArea() {
  if (exportDownload.disabled) return;
  exportDrag = null;
  exportOverlay.classList.add('hidden');
  exportOpener?.focus({preventScroll: true});
}

exportFrame.addEventListener('pointerdown', event => {
  const edge = event.target.dataset.edge;
  if (!edge || exportDownload.disabled || exportDrag || event.button !== 0) return;
  exportDrag = {edge, rect: exportRect, x: event.clientX, y: event.clientY, id: event.pointerId};
  event.target.setPointerCapture(event.pointerId);
});
exportFrame.addEventListener('pointermove', event => {
  if (event.pointerId !== exportDrag?.id) return;
  const {rect, edge, x, y} = exportDrag;
  setExportRect(rect, edge, event.clientX - x, event.clientY - y);
});
exportFrame.addEventListener('lostpointercapture', event => {
  if (event.pointerId === exportDrag?.id) exportDrag = null;
});
exportFrame.addEventListener('keydown', event => {
  const offset = {ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1]}[event.key];
  if (!offset || !event.target.dataset.edge || exportDownload.disabled) return;
  event.preventDefault();
  const step = event.shiftKey ? 1 : 10;
  setExportRect(exportRect, event.target.dataset.edge, offset[0] * step, offset[1] * step);
});
new ResizeObserver(() => {
  if (exportRect && !exportOverlay.classList.contains('hidden')) setExportRect(exportRect);
}).observe(document.querySelector('.map-region'));

function captureExportArea(rect) {
  const source = map.getCanvas();
  const sx = source.width / source.clientWidth;
  const sy = source.height / source.clientHeight;
  const left = Math.round(rect.x * sx);
  const top = Math.round(rect.y * sy);
  const width = Math.round((rect.x + rect.width) * sx) - left;
  const height = Math.round((rect.y + rect.height) * sy) - top;
  if (!width || !height) throw new Error('The selected area is too small.');
  if (map.getBearing() !== 0 || map.getPitch() !== 0) throw new Error('Reset the map to north up, then try again.');
  const nw = map.unproject([left / sx, top / sy]);
  const se = map.unproject([(left + width) / sx, (top + height) / sy]);
  if (nw.lng < -180 || se.lng > 180 || nw.lng >= se.lng || nw.lat <= se.lat) {
    throw new Error('Choose an area within a single world view.');
  }
  const canvas = document.createElement('canvas');
  canvas.width = width;
  canvas.height = height;
  const ctx = canvas.getContext('2d');
  const crop = document.createElement('canvas');
  crop.width = width;
  crop.height = height;
  crop.getContext('2d').drawImage(source, left, top, width, height, 0, 0, width, height);
  const latSpan = nw.lat - se.lat;
  const lonSpan = se.lng - nw.lng;
  // Resample the Mercator crop to equal latitude rows for the PDF and its affine importer.
  for (let row = 0; row < height; row++) {
    const y0 = map.project([nw.lng, nw.lat - latSpan * row / height]).y * sy - top;
    const y1 = map.project([nw.lng, nw.lat - latSpan * (row + 1) / height]).y * sy - top;
    ctx.drawImage(crop, 0, y0, width, y1 - y0, 0, row, width, 1);
  }

  for (const pin of pins) {
    const [lon, lat] = pin.coordinate;
    if (lon < nw.lng || lon > se.lng || lat < se.lat || lat > nw.lat) continue;
    const x = (lon - nw.lng) * width / lonSpan;
    const y = (nw.lat - lat) * height / latSpan;
    const radius = 10 * sx;
    ctx.beginPath();
    ctx.arc(x, y, radius, 0, Math.PI * 2);
    ctx.fillStyle = '#313438';
    ctx.fill();
    ctx.strokeStyle = '#fff';
    ctx.lineWidth = 2 * sx;
    ctx.stroke();
    ctx.fillStyle = '#fff';
    ctx.font = 13 * sx + 'px system-ui, Apple Color Emoji, sans-serif';
    ctx.textAlign = 'center';
    ctx.textBaseline = 'middle';
    ctx.fillText(pinIcons.get(pin.icon)[0], x, y);
  }

  const centerLat = (nw.lat + se.lat) / 2;
  const spanKm = routeLength([[nw.lng, centerLat], [se.lng, centerLat]]);
  const unitsPerKm = unitSystem === 'imperial' ? 0.621371 : 1;
  const maxLength = spanKm * unitsPerKm * .28;
  const base = 10 ** Math.floor(Math.log10(maxLength));
  const length = [5, 2, 1].map(n => n * base).find(n => n <= maxLength);
  const imperial = unitSystem === 'imperial';
  const scaleText = length < 1
    ? Math.round(length * (imperial ? 5280 : 1000)) + (imperial ? ' ft' : ' m')
    : Number(length.toPrecision(2)) + (imperial ? ' mi' : ' km');
  const barWidth = width * length / (spanKm * unitsPerKm);
  const badgeScale = Math.min(sx, width / 115, height / 80);
  ctx.scale(badgeScale, badgeScale);
  const w = width / badgeScale, h = height / badgeScale, bar = barWidth / badgeScale;
  ctx.font = 'bold 9px Arial';
  ctx.textAlign = 'center';
  ctx.textBaseline = 'middle';
  const scaleBoxWidth = Math.max(bar, ctx.measureText(scaleText).width) + 12;
  ctx.fillStyle = '#fffffff0';
  ctx.fillRect(5, h - 29, scaleBoxWidth, 24);
  ctx.fillRect(w - 29, 5, 24, 33);
  ctx.fillStyle = '#26342a';
  ctx.strokeStyle = '#26342a';
  ctx.lineWidth = 1.5;
  const barLeft = 5 + (scaleBoxWidth - bar) / 2;
  ctx.beginPath();
  ctx.moveTo(barLeft, h - 10);
  ctx.lineTo(barLeft, h - 14);
  ctx.lineTo(barLeft + bar, h - 14);
  ctx.lineTo(barLeft + bar, h - 10);
  ctx.stroke();
  ctx.fillText(scaleText, 5 + scaleBoxWidth / 2, h - 22);
  ctx.fillText('N', w - 17, 12);
  ctx.beginPath();
  ctx.moveTo(w - 17, 18);
  ctx.lineTo(w - 22, 32);
  ctx.lineTo(w - 17, 29);
  ctx.lineTo(w - 12, 32);
  ctx.closePath();
  ctx.fill();

  const corners = [
    {lat: se.lat, lon: nw.lng}, {lat: se.lat, lon: se.lng},
    {lat: nw.lat, lon: nw.lng}, {lat: nw.lat, lon: se.lng}
  ];
  return {canvas, corners};
}

function captureOnNextRender(rect) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      map.off('render', capture);
      reject(new Error('The map could not render. Try again.'));
    }, 3000);
    function capture() {
      clearTimeout(timer);
      try {
        if (map.isMoving() || rect !== exportRect) throw new Error('The selection changed. Try again.');
        // Copy WebGL pixels inside the render callback, before the browser clears the buffer.
        resolve(captureExportArea(rect));
      } catch (error) {
        reject(error);
      }
    }
    map.once('render', capture);
    map.triggerRepaint();
  });
}

async function downloadGeoPdf() {
  exportDownload.disabled = cancelExport.disabled = true;
  exportDownload.textContent = 'Preparing map…';
  exportStatus.textContent = '';
  try {
    if (!map.loaded() || map.isMoving()) throw new Error('Wait for the map to finish loading, then try again.');
    const {canvas, corners} = await captureOnNextRender(exportRect);
    const image = await new Promise(resolve => canvas.toBlob(resolve, 'image/jpeg', .94));
    if (!image) throw new Error('The map image could not be encoded.');
    const jpeg = new Uint8Array(await image.arrayBuffer());
    const orientation = document.querySelector('#pdf-orientation').value;
    const place = selectedRegion?.name || 'Offline Map Region';
    const bytes = buildGeoPdf(jpeg, canvas.width, canvas.height, orientation, corners, 'TrailMap - ' + place);
    const url = URL.createObjectURL(new Blob([bytes], {type: 'application/pdf'}));
    const link = document.createElement('a');
    const name = place.replace(/[^a-z0-9]+/gi, '-').replace(/^-|-$/g, '');
    link.href = url;
    link.download = 'TrailMap-' + name + '-' + new Date().toISOString().slice(0, 10) + '.pdf';
    link.click();
    setTimeout(() => URL.revokeObjectURL(url), 30000);
    exportStatus.textContent = 'GeoPDF ready · ' + Math.round(bytes.length / 1024) + ' KB';
  } catch (error) {
    exportStatus.textContent = error.message;
  } finally {
    exportDownload.disabled = cancelExport.disabled = false;
    exportDownload.textContent = 'Download GeoPDF';
  }
}

document.querySelector('#print-area').onclick = openExportArea;
document.querySelector('#export-btn').onclick = openExportArea;
cancelExport.onclick = closeExportArea;
exportDownload.onclick = downloadGeoPdf;
let placeIndex;
async function loadPlaces(){if(placeIndex)return placeIndex;try{const response=await fetch('/api/v1/places');placeIndex=response.ok?await response.json():[]}catch{placeIndex=[]}return placeIndex}
document.querySelector('#search').addEventListener('keydown',async e=>{if(e.key!=='Enter')return;const raw=e.target.value.trim(),q=raw.toLowerCase(),r=regions.find(x=>x.name.toLowerCase().includes(q)||x.detail.toLowerCase().includes(q));if(r){selectRegion(r,[...document.querySelectorAll('.region-card')][regions.indexOf(r)]);return}const route=routes.find(x=>x.name.toLowerCase().includes(q));if(route){selectRoute(route.id);toastMessage(`Opened ${route.name}.`);return}const match=raw.match(/^\s*(-?\d+(?:\.\d+)?)\s*[, ]\s*(-?\d+(?:\.\d+)?)\s*$/);if(match){const lat=Number(match[1]),lon=Number(match[2]);if(Math.abs(lat)<=90&&Math.abs(lon)<=180){map.flyTo({center:[lon,lat],zoom:13});document.querySelector('#area-name').textContent='Coordinate preview';toastMessage('Coordinate preview · use Add point to place a route point.');return}}const places=await loadPlaces(),fold=name=>String(name||'').normalize('NFKD').replace(/[\u0300-\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]+/g,' ').trim(),qn=fold(raw),ranked=places.map(item=>{const nn=fold(item.name);let score=-1;if(nn===qn)score=0;else if(nn.startsWith(qn))score=1;else if(nn.includes(qn))score=2;return{item,score}}).filter(c=>c.score>=0&&c.item.name).sort((a,b)=>a.score-b.score||String(a.item.name).length-String(b.item.name).length),place=qn?ranked[0]?.item:null;if(place&&Array.isArray(place.coordinate)&&place.coordinate.length===2){map.flyTo({center:[place.coordinate[0],place.coordinate[1]],zoom:14});document.querySelector('#area-name').textContent=place.name;toastMessage(`Found ${place.name} in the Tahoe pack.`);return}toastMessage('Search pilot regions, saved routes, places, or enter latitude, longitude.');});
document.addEventListener('keydown',e=>{if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'){e.preventDefault();document.querySelector('#search').focus()}if(e.key==='Escape'){if(!exportOverlay.classList.contains('hidden'))closeExportArea();else if(placementMode)setPlacement(null)}});
let toastTimer;function toastMessage(text){toast.textContent=text;toast.classList.add('show');clearTimeout(toastTimer);toastTimer=setTimeout(()=>toast.classList.remove('show'),2900)}
