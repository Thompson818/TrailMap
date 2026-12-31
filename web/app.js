/* TrailMap Phase 4 browser prototype. OSM roads and trails load for the selected pilot. */
const regions = [
  {id:'tahoe',name:'Tahoe / Desolation',detail:'Sierra Nevada · Forest & Wilderness',icon:'◈',center:[-120.18,38.93],zoom:11.4,bbox:[38.71,-120.455,39.15,-119.915],base:'base.pmtiles',baseUrl:`pmtiles://${location.origin}/pack/base.pmtiles`,dem:'terrain.pmtiles',contours:'contours.pmtiles'},
  {id:'glacier',name:'Glacier National Park',detail:'Montana · National Park',icon:'❄️',center:[-113.44,48.75],zoom:10.2,bbox:[48.40,-114.25,49.02,-113.12],base:'glacier-national-park-base.pmtiles',baseUrl:`pmtiles://${location.origin}/pack/glacier-national-park-base.pmtiles`,dem:'glacier-terrain.pmtiles',contours:'glacier-contours.pmtiles'}
];
// Advertised coverage footprints per the map architecture coverage contract
// (Plans/TrailMap-Map-Architecture-and-Label-Handoff.md §Coverage contract):
// [west, south, east, north] rectangles that every layer must share. Mirrors
// web/coverage-fixtures.json — keep both in sync when footprints change.
const COVERAGE_FOOTPRINTS={
  tahoe:[-120.455,38.710,-119.915,39.150],
  glacier:[-114.25,48.40,-113.12,49.02]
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
if(window.pmtiles&&window.maplibregl?.addProtocol){pmtilesProtocol=new pmtiles.Protocol();maplibregl.addProtocol('pmtiles',pmtilesProtocol.tile);}
const map=new maplibregl.Map({container:'map',style:{version:8,glyphs:location.origin+location.pathname.replace(/[^/]*$/,'')+'fonts/{fontstack}/{range}.pbf',sources:{},layers:[{id:'empty-background',type:'background',paint:{'background-color':TrailMapCartography.background}}],transition:{duration:350,delay:0}},center:regions[0].center,zoom:regions[0].zoom,pitch:0,maxPitch:0,dragRotate:false,touchPitch:false,hash:false,attributionControl:true});
map.addControl(new maplibregl.NavigationControl({showCompass:false,showZoom:false}),'top-right');
map.touchZoomRotate.disableRotation();
map.doubleClickZoom.disable();
const ROUTE_PALETTE=[{name:'Trail orange',color:'#ce5f32'},{name:'River blue',color:'#4387d1'},{name:'Lake teal',color:'#30afa3'},{name:'Pine green',color:'#76b947'},{name:'Wildflower',color:'#ab72d5'},{name:'Sun gold',color:'#e3b341'},{name:'Berry',color:'#e75d78'}];
const LEGACY_ROUTE_COLORS={'#d98b3a':'#e3b341','#ad5d44':'#ce5f32','#c29a4b':'#e3b341','#a95255':'#e75d78','#83714b':'#76b947'};
function routeColorFromData(color,fallback){const normalized=String(color||'').toLowerCase();return ROUTE_PALETTE.find(option=>option.color===normalized)?.color||LEGACY_ROUTE_COLORS[normalized]||fallback}
function makeSegment(name='Segment 1',color=null){return{id:crypto.randomUUID(),name,color:color||ROUTE_PALETTE[0].color,points:[],hidden:false,network:[],direct:[]}}
function makeRoute(name='Route 1'){const used=new Set(routes.flatMap(route=>route.segments.map(segment=>segment.color))),available=ROUTE_PALETTE.find(option=>!used.has(option.color));if(!available)return null;const segment=makeSegment('Segment 1',available.color);return{id:crypto.randomUUID(),name,segments:[segment],activeSegmentId:segment.id,network:[],direct:[],pins:[]}}
function pointFromData(p){return{id:p.id||crypto.randomUUID(),order:Number.isInteger(p.order)?p.order:null,name:String(p.name||'Point'),coordinates:p.coordinates.map(Number)}}
function restoreSavedElevation(segment, elevation) {
  if (!Array.isArray(elevation?.samples)) return;
  const samples = elevation.samples.filter(sample => Number.isFinite(sample?.distanceMeters) && sample.distanceMeters >= 0)
    .map(sample => ({distance: sample.distanceMeters,
      elevation: Number.isFinite(sample.elevationMeters) ? sample.elevationMeters : null,
      coordinate: validCoordinate(sample.coordinates) ? sample.coordinates : null}));
  const drawable = samples.some((sample, i) => i && Number.isFinite(sample.elevation)
    && Number.isFinite(samples[i-1].elevation) && sample.distance > samples[i-1].distance);
  if (!drawable || samples.some((sample, i) => i && sample.distance <= samples[i-1].distance)) return;
  segment.profile = {key: `saved:${segment.id}`, samples, stats: summarizeElevation(samples), status: 'ready'};
}
function restoreRoutes(){try{const saved=JSON.parse(localStorage.getItem('trailmap.routes')||'[]');if(!Array.isArray(saved))return[];return saved.filter(r=>r&&(Array.isArray(r.points)||Array.isArray(r.segments))).map((r,i)=>{const fallbackColor=ROUTE_PALETTE[i%ROUTE_PALETTE.length].color,segments=Array.isArray(r.segments)&&r.segments.length?r.segments.map((s,j)=>{const segment={...makeSegment(String(s.name||`Segment ${j+1}`),routeColorFromData(s.color,fallbackColor)),id:s.id||crypto.randomUUID(),hidden:!!s.hidden,points:(s.points||[]).filter(p=>Array.isArray(p.coordinates)&&p.coordinates.length===2).map(pointFromData),geometry:Array.isArray(s.geometry)?s.geometry.filter(validCoordinate):[],savedLegs:restoreRouteLegs(s.legs),savedElevation:s.elevation};if(!segment.savedLegs&&segment.geometry.length>1)segment.savedLegs=[{type:'network',coordinates:segment.geometry}];restoreSavedElevation(segment,s.elevation);return segment}): [{...makeSegment('Segment 1',routeColorFromData(r.color,fallbackColor)),points:r.points.filter(p=>Array.isArray(p.coordinates)&&p.coordinates.length===2).map(pointFromData),savedLegs:restoreRouteLegs(r.legs)}];return{id:r.id||crypto.randomUUID(),name:String(r.name||`Route ${i+1}`),segments,activeSegmentId:r.activeSegmentId||segments[0].id,pins:Array.isArray(r.pins)?r.pins:[],network:[],direct:[]}})}catch{return[]}}
let routes=restoreRoutes();if(!routes.length)routes=[makeRoute()];let nextPointOrder=1;const orderByPointId=new Map();for(const route of routes)for(const point of route.segments.flatMap(s=>s.points)){if(orderByPointId.has(point.id))point.order=orderByPointId.get(point.id);else{point.order=Number.isInteger(point.order)&&point.order>0?point.order:nextPointOrder;orderByPointId.set(point.id,point.order)}nextPointOrder=Math.max(nextPointOrder,point.order+1)}let savedActiveRoute=null;try{savedActiveRoute=localStorage.getItem('trailmap.activeRoute')}catch{}let activeRouteId=routes.some(r=>r.id===savedActiveRoute)?savedActiveRoute:routes[0].id;let activeSegmentId=activeRoute().activeSegmentId;let routePoints=activeSegment().points;
let selectedRegion=null,routeMarkers=[];
let placementMode=null,movingPointId=null,probeMode=false,profileCursorMarker=null,profileHoverDistance=null;
const elevationCache=new Map();try{for(const [key,value] of JSON.parse(localStorage.getItem('trailmap.elevationCache')||'[]'))if(Array.isArray(value))elevationCache.set(key,value)}catch{}
let unitSystem='imperial';try{unitSystem=localStorage.getItem('trailmap.units')||'imperial'}catch{}const scaleControl=new maplibregl.ScaleControl({maxWidth:110,unit:unitSystem});
map.addControl(scaleControl,'bottom-left');document.querySelector('#units').value=unitSystem;
const regionList=document.querySelector('#region-list'),toast=document.querySelector('#toast');
function activeRoute(){return routes.find(r=>r.id===activeRouteId)||routes[0]}
function activeSegment(){const route=activeRoute();return route.segments.find(s=>s.id===activeSegmentId)||route.segments[0]}
function allRoutePoints(route){return route.segments.flatMap(segment=>segment.points)}
function persistRoutes(){try{localStorage.setItem('trailmap.routes',JSON.stringify(routes.map(route=>({id:route.id,name:route.name,activeSegmentId:route.activeSegmentId,segments:route.segments.map(segment=>({id:segment.id,name:segment.name,color:segment.color,points:segment.points,geometry:segment.geometry||[],hidden:segment.hidden,legs:segment.legs??segment.savedLegs,elevation:segment.profile?.samples?{samples:segment.profile.samples.map(sample=>({distanceMeters:sample.distance,elevationMeters:sample.elevation,coordinates:sample.coordinate})),gainMeters:segment.profile.stats?.gain??null,lossMeters:segment.profile.stats?.loss??null,distanceMeters:(segment.distance||0)*1000}:segment.savedElevation})),pins:route.pins||[]}))));localStorage.setItem('trailmap.activeRoute',activeRouteId)}catch{}}
function renumberPointOrders(){const unique=new Map();for(const route of routes)for(const point of allRoutePoints(route))if(!unique.has(point.id))unique.set(point.id,point.order);const ordered=[...unique.entries()].sort((a,b)=>a[1]-b[1]);const order=new Map(ordered.map(([id],i)=>[id,i+1]));for(const route of routes)for(const point of allRoutePoints(route))point.order=order.get(point.id);nextPointOrder=order.size+1}
renumberPointOrders();
regions.forEach((r,i)=>{const button=document.createElement('button');button.className='region-card';button.innerHTML=`<span class="region-thumb">${r.icon}</span><span class="region-info"><b>${r.name}</b><small>${r.detail}</small></span><span class="region-arrow">›</span>`;button.addEventListener('click',()=>selectRegion(r,button));regionList.append(button);if(i===0)button.classList.add('active');});
document.getElementById('frame-glacier').onclick=()=>{const r=regions.find(x=>x.id==='glacier');if(r)selectRegion(r,null);};
function selectRegion(region,button){mapControls?.resetTerrain();selectedRegion=region;syncLayerMenu();document.querySelectorAll('.region-card').forEach(x=>x.classList.remove('active'));button?.classList.add('active');document.querySelector('#area-name').textContent=region.name;map.flyTo({center:region.center,zoom:region.zoom,duration:950});setPlacement(null);loadPilotNetwork(region);installCartography(region);recomputeAllRoutes();}
map.on('load',()=>{
  map.addSource('pilot-network',{type:'geojson',data:{type:'FeatureCollection',features:[]}});
  map.addLayer({id:'pilot-roads',type:'line',source:'pilot-network',filter:['in',['get','highway'],['literal',['residential','unclassified','service','tertiary','secondary','primary','track','road','living_street']]],paint:{'line-color':'#cbd3d8','line-width':['interpolate',['linear'],['zoom'],9,.9,12,1.6,15,2.7],'line-opacity':.96}});
  map.addLayer({id:'pilot-trails',type:'line',source:'pilot-network',filter:['!', ['in',['get','highway'],['literal',['residential','unclassified','service','tertiary','secondary','primary','track','road','living_street']]]],paint:{'line-color':'#a3804f','line-width':['interpolate',['linear'],['zoom'],9,.9,12,1.8,15,3],'line-dasharray':[1.15,1.25],'line-opacity':.96}});
  ensureCoverageLayers();
  void TrailMapCartography.loadIcons(map).catch(error=>console.warn('Cartography icons unavailable',error));
  selectedRegion=regions[0];
  installCartography(selectedRegion);
  layerMenuButton.hidden = true;
  mapControls=TrailMapMapControls.mount({map,regions,
    selectRegion:region=>selectRegion(region,regionList.children[regions.indexOf(region)]),
    getRegionId:()=>selectedRegion?.id,
    getFootprint:()=>COVERAGE_FOOTPRINTS[selectedRegion?.id],
    getSearchEntries:()=>cartographySearch,
    canEnterTerrain:()=>!placementMode&&exportOverlay.classList.contains('hidden'),
    preferredLayers:cartographyLayerPrefs,
    onLayerChange:(group,enabled)=>{
      cartographyLayerPrefs[group]=enabled;
      if(group==='labels'||group==='contours')mapLayerPrefs[group]=enabled;
      labelToggle.checked=mapLayerPrefs.labels;
      contourToggle.checked=mapLayerPrefs.contours;
      localStorage.setItem('trailmap.layer.'+group,String(enabled));
      updateCartographyVector();
    }});
  syncLayerMenu();
  renderRouteList();renderSegments();renderWaypointList();syncWaypointMarkers();renderPins();recomputeAllRoutes();
  if(selectedRegion)loadPilotNetwork(selectedRegion);
});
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
const mapLayerPrefs={labels:localStorage.getItem('trailmap.layer.labels')!=='false',contours:localStorage.getItem('trailmap.layer.contours')!=='false'};
const cartographyLayerPrefs=Object.fromEntries(Object.keys(TrailMapCartography.layerGroups).map(group=>[group,localStorage.getItem('trailmap.layer.'+group)!=='false']));
Object.assign(cartographyLayerPrefs,mapLayerPrefs);
let mapControls;
const emptyCartographyCollection=()=>({type:'FeatureCollection',features:[]});
const cartographyAssetCache=new Map();
const cartographySourceIds=['region-base','region-terrain','region-contours','cartography-trails','cartography-boundaries','offline-footprint'];
let cartographyRequest=0;
let cartographyInstalledRegion=null;
let cartographyOverlayReady=null;
let cartographySearch=[];
let cartographyLayerIds=[];
const cartographySymbolLayerIds=new Set();

function cartographyFootprint(region){
  const footprint=COVERAGE_FOOTPRINTS[region.id];
  return footprint?{west:footprint[0],south:footprint[1],east:footprint[2],north:footprint[3]}:null;
}

function removeCartographyContent(){
  for(const id of [...cartographyLayerIds].reverse())if(map.getLayer(id))map.removeLayer(id);
  cartographyLayerIds=[];
  cartographyOverlayReady=null;
  cartographySearch=[];
  cartographySymbolLayerIds.clear();
  for(const id of [...cartographySourceIds].reverse())if(map.getSource(id))map.removeSource(id);
  cartographyInstalledRegion=null;
}

function cartographySources(region,footprint){
  return {
    'region-base':{type:'vector',url:region.baseUrl||`pmtiles://${location.origin}/pack/${region.base}`,attribution:'Map data © OpenStreetMap contributors · Federal names/water © USGS GNIS/NHD'},
    'region-terrain':{type:'raster-dem',url:`pmtiles://${location.origin}/pack/${region.dem}`,encoding:'terrarium',tileSize:region.terrainTileSize||256,attribution:'Elevation © USGS 3DEP'},
    'region-contours':{type:'vector',url:`pmtiles://${location.origin}/pack/${region.contours}`,attribution:'Elevation © USGS 3DEP'},
    'cartography-trails':{type:'geojson',data:emptyCartographyCollection(),tolerance:.15,buffer:192},
    'cartography-boundaries':{type:'geojson',data:emptyCartographyCollection(),tolerance:.15,buffer:192,
      attribution:'Boundaries © USGS PAD-US · USDA Forest Service · National Park Service · OpenStreetMap contributors'},
    'offline-footprint':{type:'geojson',data:TrailMapCartography.mask(footprint)}
  };
}

function fetchCartographyAssets(regionId){
  if(!cartographyAssetCache.has(regionId)){
    const request=fetch(`/pack/cartography-${regionId}.json`).then(response=>{
      if(!response.ok)throw new Error(`Cartography overlay ${response.status}`);
      return response.json();
    }).then(data=>{
      if(data?.trails?.type!=='FeatureCollection'||data?.boundaries?.type!=='FeatureCollection'){
        throw new Error('Cartography overlay has an unexpected shape');
      }
      return {trails:data.trails,boundaries:data.boundaries,search:Array.isArray(data.search)?data.search:[]};
    }).catch(error=>{
      cartographyAssetCache.delete(regionId);
      throw error;
    });
    cartographyAssetCache.set(regionId,request);
  }
  return cartographyAssetCache.get(regionId);
}

function installCartography(region){
  const token=++cartographyRequest;
  removeCartographyContent();
  const footprint=cartographyFootprint(region);
  if(!footprint){
    console.warn(`No coverage footprint for ${region.id}`);
    return;
  }
  const beforeId=map.getLayer('coverage-outside-dim')?'coverage-outside-dim':undefined;
  const definitions=TrailMapCartography.layers(region.id);
  for(const [id,source] of Object.entries(cartographySources(region,footprint)))map.addSource(id,source);
  const addLayer=layer=>{if(beforeId)map.addLayer(layer,beforeId);else map.addLayer(layer)};
  for(const layer of definitions)addLayer(layer);
  addLayer({id:'trail-labels-base-fallback',type:'symbol',source:'region-base','source-layer':'transportation',minzoom:14.2,
    filter:['all',['has','name'],['!=',['get','name'],''],['in',['get','highway'],['literal',['path','footway','bridleway','track','steps','pedestrian','cycleway']]]],
    layout:{'symbol-placement':'line','text-rotation-alignment':'map','text-keep-upright':true,'text-max-angle':50,'text-padding':3,
      'text-font':['Noto Sans Regular'],'text-field':['coalesce',['get','name'],['get','ref'],''],'text-size':12,'symbol-spacing':320,'text-optional':true},
    paint:{'text-color':'#f4d7a5','text-halo-color':'#1d2226','text-halo-width':1.65,'text-opacity':['interpolate',['linear'],['zoom'],14.2,0,15,.92]}});
  addLayer({id:'offline-footprint-mask',type:'fill',source:'offline-footprint',
    paint:{'fill-color':TrailMapCartography.background,'fill-opacity':1,'fill-antialias':false}});
  cartographyLayerIds=definitions.map(layer=>layer.id).concat('trail-labels-base-fallback','offline-footprint-mask');
  cartographySymbolLayerIds.add('trail-labels-base-fallback');
  for(const layer of definitions)if(layer.type==='symbol')cartographySymbolLayerIds.add(layer.id);
  cartographyInstalledRegion=region.id;
  cartographyOverlayReady=null;
  updateCartographyVector();
  mapControls?.refresh();
  fetchCartographyAssets(region.id).then(assets=>{
    if(token!==cartographyRequest)return;
    const trails=map.getSource('cartography-trails');
    const boundaries=map.getSource('cartography-boundaries');
    if(trails)trails.setData(assets.trails);
    if(boundaries)boundaries.setData(assets.boundaries);
    cartographySearch=assets.search;
    cartographyOverlayReady=true;
    updateCartographyVector();
    mapControls?.refresh();
  }).catch(error=>{
    if(token!==cartographyRequest)return;
    cartographyOverlayReady=false;
    updateCartographyVector();
    mapControls?.refresh();
    if(!/Cartography overlay 404/.test(error.message))console.warn(`Cartography overlay unavailable for ${region.name}`,error);
  });
}

function updateCartographyVector(){
  const installed=cartographyInstalledRegion===selectedRegion?.id;
  for(const [group,ids] of Object.entries(TrailMapCartography.layerGroups)){
    for(const id of ids){
      if(!map.getLayer(id))continue;
      let visible=installed&&cartographyLayerPrefs[group]!==false;
      if(visible&&group!=='contours'&&cartographySymbolLayerIds.has(id))visible=cartographyLayerPrefs.labels!==false;
      map.setLayoutProperty(id,'visibility',visible?'visible':'none');
    }
  }
  for(const id of ['pilot-trails','pilot-roads']){
    if(map.getLayer(id))map.setLayoutProperty(id,'visibility','none');
  }
  const fallbackVisible=installed&&cartographyOverlayReady===false&&cartographyLayerPrefs.labels!==false&&cartographyLayerPrefs.trails!==false;
  if(map.getLayer('trail-labels-base-fallback')){
    map.setLayoutProperty('trail-labels-base-fallback','visibility',fallbackVisible?'visible':'none');
  }
  if(map.getLayer('offline-footprint-mask')){
    map.setLayoutProperty('offline-footprint-mask','visibility',installed?'visible':'none');
  }
}

const layerMenu=document.querySelector('#map-layer-menu'),layerMenuButton=document.querySelector('#layer-menu-button'),labelToggle=document.querySelector('#labels-layer-toggle'),contourToggle=document.querySelector('#contours-layer-toggle');
labelToggle.checked=mapLayerPrefs.labels;contourToggle.checked=mapLayerPrefs.contours;
function syncLayerMenu(){const hasLocal=selectedRegion?.id==='tahoe'||selectedRegion?.id==='glacier';for(const toggle of [labelToggle,contourToggle])toggle.disabled=!hasLocal;document.querySelector('#layer-menu-footnote').textContent=hasLocal?'Offline vector layers':'Select a built map region to manage its layers';}
function setLayerMenu(open){layerMenu.classList.toggle('hidden',!open);layerMenuButton.setAttribute('aria-expanded',String(open));if(open)syncLayerMenu()}
layerMenuButton.onclick=()=>setLayerMenu(layerMenu.classList.contains('hidden'));document.querySelector('#close-layer-menu').onclick=()=>setLayerMenu(false);
labelToggle.onchange=()=>{mapLayerPrefs.labels=labelToggle.checked;cartographyLayerPrefs.labels=labelToggle.checked;localStorage.setItem('trailmap.layer.labels',String(labelToggle.checked));updateCartographyVector();mapControls?.refresh()};
contourToggle.onchange=()=>{mapLayerPrefs.contours=contourToggle.checked;cartographyLayerPrefs.contours=contourToggle.checked;localStorage.setItem('trailmap.layer.contours',String(contourToggle.checked));updateCartographyVector();mapControls?.refresh()};
document.addEventListener('keydown',event=>{if(event.key==='Escape')setLayerMenu(false)});

let touchStart = null, previousTap = null, lastTouchPlacement = -Infinity;
function placeOnMap(event) {
  if (!document.querySelector('#print-overlay').classList.contains('hidden') || probeMode || map.getTerrain()) return false;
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
function inspectProbe(e){
  const probeLayers=['pilot-trails','pilot-roads',...cartographyLayerIds.filter(id=>id!=='offline-footprint-mask'&&map.getLayer(id))];
  const features=map.queryRenderedFeatures(e.point,{layers:probeLayers});
  const f=features[0],p=f?.properties||{},coords=`${e.lngLat.lat.toFixed(6)}, ${e.lngLat.lng.toFixed(6)}`,box=document.createElement('div'),title=document.createElement('strong'),desc=document.createElement('small'),copy=document.createElement('button');
  box.className='probe-popup';
  title.textContent=f?(p.name||p.Unit_Nm||p.highway||p.waterway||p.natural||p.landuse||p.leisure||'Mapped feature'):'Location probe';
  desc.textContent=`${coords} · ${f?(p.agency||p.designation||p.highway||p.waterway||p.kind||p.place||'Map feature'):'No mapped feature at this point'}`;
  copy.className='probe-copy';copy.textContent='Copy coordinates';copy.onclick=async()=>{try{await navigator.clipboard.writeText(coords);toastMessage('Coordinates copied')}catch{toastMessage(`Coordinates: ${coords}`)}};
  box.append(title,document.createElement('br'),desc,document.createElement('br'),copy);
  new maplibregl.Popup({closeButton:true,offset:12}).setLngLat(e.lngLat).setDOMContent(box).addTo(map)
}

function setPlacement(mode,id=null){
  touchStart = previousTap = null;
  placementMode = mode;
  movingPointId = id;
  if (mode) { setProbe(false); mapControls?.resetTerrain(); }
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
  const saved = JSON.parse(localStorage.getItem('trailmap.pins') || '[]');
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
  try { localStorage.setItem('trailmap.pins', JSON.stringify(pins)); }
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
  pinPlace.textContent = pin ? 'Move pin' : 'Place pin';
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
function findNearbyPoint(coordinates){const screen=map.project(coordinates),activeIds=new Set(allRoutePoints(activeRoute()).map(p=>p.id));let nearest=null,best=19;for(const route of routes)if(route.id!==activeRouteId)for(const point of allRoutePoints(route)){if(activeIds.has(point.id))continue;const p=map.project(point.coordinates),distance=Math.hypot(p.x-screen.x,p.y-screen.y);if(distance<best){nearest=point;best=distance}}return nearest}
function addRoutePoint(coordinates,reusePoint=null){const shared=reusePoint||findNearbyPoint(coordinates),point=shared?{id:shared.id,order:shared.order,name:shared.name,coordinates:[...shared.coordinates]}:{id:crypto.randomUUID(),order:nextPointOrder++,name:`Point ${nextPointOrder-1}`,coordinates};routePoints.push(point);setPlacement(null);persistRoutes();syncWaypointMarkers();renderWaypointList();updateRoute()}
function moveRoutePoint(id,coordinates){const point=allRoutePoints(activeRoute()).find(p=>p.id===id);if(!point)return;for(const route of routes)for(const linked of allRoutePoints(route))if(linked.id===id)linked.coordinates=[...coordinates];setPlacement(null);persistRoutes();syncWaypointMarkers();updateRoute()}
function syncWaypointMarkers(){routeMarkers.forEach(m=>m.remove());routeMarkers=[];const points=new Map();routes.forEach(route=>route.segments.forEach(segment=>segment.points.forEach(point=>{if(segment.hidden)return;const current=points.get(point.id);if(!current||route.id===activeRouteId)points.set(point.id,{route,segment,point})})));for(const {route,segment,point} of points.values()){const el=document.createElement('div');el.className='waypoint-marker';el.style.background=segment.color;el.textContent=String(point.order);el.title=`${route.name} · ${segment.name} · Point ${point.order}: ${point.name}`;const marker=new maplibregl.Marker({element:el,draggable:true}).setLngLat(point.coordinates).addTo(map);marker.on('dragend',()=>{activeRouteId=route.id;activeSegmentId=segment.id;routePoints=segment.points;const ll=marker.getLngLat();moveRoutePoint(point.id,[ll.lng,ll.lat]);renderWaypointList();renderRouteList();renderSegments()});routeMarkers.push(marker)}}
function renderWaypointList(){const list=document.querySelector('#waypoint-list');list.replaceChildren();document.querySelector('#active-segment-label').textContent=activeSegment().name;const guidance=document.querySelector('#planner-guidance');if(guidance)guidance.textContent=routePoints.length?'Add points along the route. Add segment continues from this segment’s last point.':'Double-click the map to add your starting point.';if(!routePoints.length){const empty=document.createElement('p');empty.className='empty-waypoints';empty.textContent='Double-click or double-tap the map to add a point.';list.append(empty);return}routePoints.forEach(point=>{const row=document.createElement('div');row.className='waypoint-row';const badge=document.createElement('span');badge.className='waypoint-order';badge.style.background=activeSegment().color;badge.textContent=String(point.order);const name=document.createElement('input');name.className='waypoint-name';name.value=point.name;name.setAttribute('aria-label',`Name point ${point.order}`);name.addEventListener('input',()=>{point.name=name.value;syncWaypointMarkers();persistRoutes()});const move=document.createElement('button');move.className='waypoint-move';move.textContent='Move';move.setAttribute('aria-label',`Move point ${point.order}`);move.onclick=()=>setPlacement('move',point.id);const remove=document.createElement('button');remove.className='waypoint-delete';remove.textContent='×';remove.title=`Delete ${point.name}`;remove.setAttribute('aria-label',`Delete point ${point.order}`);remove.onclick=()=>deleteRoutePoint(point.id);row.append(badge,name,move,remove);list.append(row)})}
function restoreSegmentJunction(route,segment){const index=route.segments.indexOf(segment);if(index<=0||segment.points.length)return;const previous=[...route.segments.slice(0,index)].reverse().find(item=>item.points.length);const endpoint=previous?.points.at(-1);if(endpoint)segment.points.push({...endpoint,coordinates:[...endpoint.coordinates]})}
function deleteRoutePoint(id){setPlacement(null);const segment=activeSegment();segment.points=segment.points.filter(p=>p.id!==id);restoreSegmentJunction(activeRoute(),segment);routePoints=segment.points;renumberPointOrders();persistRoutes();syncWaypointMarkers();renderWaypointList();updateRoute()}
function renderRouteList(){const picker=document.querySelector('#route-picker');if(picker){picker.replaceChildren();routes.forEach((route,index)=>picker.add(new Option(`${index+1}. ${route.name}`,route.id,route.id===activeRouteId,route.id===activeRouteId)));picker.value=activeRouteId;const name=document.querySelector('#active-route-name');if(name&&name.value!==activeRoute().name)name.value=activeRoute().name}const add=document.querySelector('#new-route');if(add)add.disabled=false}
function renderSegments(){const list=document.querySelector('#segment-list');list.replaceChildren();activeRoute().segments.forEach((segment,index)=>{const row=document.createElement('div');row.className=`segment-item${segment.id===activeSegmentId?' active':''}${segment.hidden?' hidden-segment':''}`;const toggle=()=>{if(segment.hidden){activeSegmentId=segment.id;activeRoute().activeSegmentId=segment.id;routePoints=segment.points;segment.hidden=false}else segment.hidden=true;persistRoutes();renderSegments();syncWaypointMarkers();renderAllRouteLayers();drawProfile()};const number=document.createElement('button');number.type='button';number.className='segment-toggle';number.setAttribute('aria-pressed',String(!segment.hidden));number.title=`${segment.hidden?'Show':'Hide'} ${segment.name} on map and elevation plot`;number.textContent=String(index+1);number.style.background=segment.color;number.onclick=toggle;const name=document.createElement('button');name.type='button';name.className='segment-name segment-name-button';name.textContent=segment.name;name.title=`Click to show or hide ${segment.name}; double-click to rename`;name.onclick=toggle;name.ondblclick=()=>{const next=window.prompt('Segment name',segment.name);if(next===null)return;segment.name=next.trim()||`Segment ${index+1}`;persistRoutes();renderSegments();renderWaypointList();renderRouteStats()};const color=document.createElement('select');color.className='route-color-select';color.setAttribute('aria-label',`Color for ${segment.name}`);ROUTE_PALETTE.forEach(option=>color.add(new Option(option.name,option.color)));color.value=segment.color;color.onchange=()=>{segment.color=color.value;persistRoutes();renderSegments();syncWaypointMarkers();renderWaypointList();renderAllRouteLayers();drawProfile()};const remove=document.createElement('button');remove.type='button';remove.className='segment-delete';remove.textContent='×';remove.title=`Delete ${segment.name}`;remove.setAttribute('aria-label',`Delete ${segment.name}`);remove.onclick=()=>deleteSegment(activeRoute(),segment.id);row.append(number,name,color,remove);list.append(row)})}
function selectRoute(id){activeRouteId=id;activeSegmentId=activeRoute().activeSegmentId||activeRoute().segments[0].id;routePoints=activeSegment().points;persistRoutes();setPlacement(null);renderRouteList();renderSegments();renderWaypointList();syncWaypointMarkers();renderAllRouteLayers();updateRoute()}
document.querySelector('#new-route').onclick=()=>{const route=makeRoute(`Route ${routes.length+1}`);if(!route)return;routes.push(route);activeRouteId=route.id;activeSegmentId=route.activeSegmentId;routePoints=activeSegment().points;persistRoutes();renderRouteList();renderSegments();renderWaypointList();syncWaypointMarkers();renderAllRouteLayers();updateRoute()};
document.querySelector('#route-picker').onchange=e=>selectRoute(e.target.value);
document.querySelector('#active-route-name').onchange=e=>{activeRoute().name=e.target.value.trim()||'Untitled route';e.target.value=activeRoute().name;persistRoutes();renderRouteList();syncWaypointMarkers();renderWaypointList();renderRouteStats()};
document.querySelector('#save-route').onclick=()=>{const route=activeRoute();route.name=document.querySelector('#active-route-name').value.trim()||'Untitled route';const saved=JSON.parse(localStorage.getItem('trailmap.savedRoutes')||'[]');const index=saved.findIndex(item=>item.id===route.id);const snapshot=JSON.parse(JSON.stringify(route));if(index<0)saved.push(snapshot);else saved[index]=snapshot;localStorage.setItem('trailmap.savedRoutes',JSON.stringify(saved));persistRoutes();document.querySelector('#route-state').textContent='SAVED';toastMessage(`${route.name} saved on this device.`);renderRouteList()};
document.querySelector('#new-segment').onclick=()=>{const route=activeRoute(),previous=[...route.segments].reverse().find(item=>item.points.length);if(!previous){const empty=route.segments.find(item=>!item.points.length);if(empty){activeSegmentId=empty.id;route.activeSegmentId=empty.id;routePoints=empty.points}else toastMessage('Add a starting point before creating another segment.');return}const endpoint=previous.points.at(-1),segment=makeSegment(`Segment ${route.segments.length+1}`,ROUTE_PALETTE[route.segments.length%ROUTE_PALETTE.length].color);segment.points=[{...endpoint,coordinates:[...endpoint.coordinates]}];route.segments.push(segment);activeSegmentId=segment.id;route.activeSegmentId=segment.id;routePoints=segment.points;persistRoutes();renderSegments();renderWaypointList();syncWaypointMarkers();updateRoute()};
function removeSegmentFromRoute(route,id){const index=route.segments.findIndex(segment=>segment.id===id);if(index<0)return null;const [removed]=route.segments.splice(index,1);return{removed,index,activeId:route.segments[Math.min(index,route.segments.length-1)]?.id||null}}
function deleteSegment(route,id){const segment=route.segments.find(item=>item.id===id);if(!segment||!window.confirm(`Delete segment “${segment.name}”?`))return;const removed=removeSegmentFromRoute(route,id);for(const kind of ['network','direct']){const sourceId=`route-${route.id}-${removed.removed.id}-${kind}`,layerId=`${sourceId}-line`;if(map.getLayer(layerId))map.removeLayer(layerId);if(map.getSource(sourceId))map.removeSource(sourceId)}if(!route.segments.length){const used=new Set(routes.flatMap(item=>item===route?[]:item.segments.map(item=>item.color)));const color=ROUTE_PALETTE.find(option=>!used.has(option.color))?.color||ROUTE_PALETTE[0].color;route.segments.push(makeSegment('Segment 1',color))}if(activeRouteId===route.id){activeSegmentId=removed.activeId||route.segments[0].id;route.activeSegmentId=activeSegmentId;routePoints=activeSegment().points}setPlacement(null);persistRoutes();renderSegments();renderWaypointList();syncWaypointMarkers();renderAllRouteLayers();updateRoute();toastMessage(`${segment.name} deleted.`)}
function deleteRouteLayers(id){for(const route of routes.filter(r=>r.id===id))for(const segment of route.segments)for(const kind of ['network','direct']){const sourceId=`route-${route.id}-${segment.id}-${kind}`,layerId=`${sourceId}-line`;if(map.getLayer(layerId))map.removeLayer(layerId);if(map.getSource(sourceId))map.removeSource(sourceId)}}
function deleteRoute(id){const target=routes.find(route=>route.id===id);if(!target||!window.confirm(`Delete route “${target.name}” and all its segments?`))return;deleteRouteLayers(id);routes=routes.filter(route=>route.id!==id);let saved=[];try{saved=JSON.parse(localStorage.getItem('trailmap.savedRoutes')||'[]')}catch{}localStorage.setItem('trailmap.savedRoutes',JSON.stringify(saved.filter(route=>route.id!==id)));if(!routes.length){const replacement=makeRoute('New route');routes.push(replacement);activeRouteId=replacement.id}else if(activeRouteId===id)activeRouteId=routes[0].id;activeSegmentId=activeRoute().activeSegmentId||activeRoute().segments[0].id;routePoints=activeSegment().points;setPlacement(null);persistRoutes();renderRouteList();renderSegments();renderWaypointList();syncWaypointMarkers();renderAllRouteLayers();updateRoute()}
document.querySelector('#delete-route').onclick=()=>deleteRoute(activeRouteId);
function renderAllRouteLayers(){if(!map.getSource('pilot-network'))return;routes.forEach(route=>route.segments.forEach(segment=>{for(const kind of ['network','direct']){const sourceId=`route-${route.id}-${segment.id}-${kind}`,layerId=`${sourceId}-line`,coords=segment[kind]||[],data={type:'Feature',properties:{},geometry:{type:'MultiLineString',coordinates:coords}};if(map.getSource(sourceId))map.getSource(sourceId).setData(data);else{map.addSource(sourceId,{type:'geojson',data});map.addLayer({id:layerId,type:'line',source:sourceId,layout:{visibility:segment.hidden?'none':'visible'},paint:{'line-color':segment.color,'line-width':kind==='network'?4:3.5,'line-opacity':kind==='network'?1:.95,...(kind==='direct'?{'line-dasharray':[2.5,1.5]}:{})}})}if(map.getLayer(layerId)){map.setPaintProperty(layerId,'line-color',segment.color);map.setLayoutProperty(layerId,'visibility',segment.hidden?'none':'visible')}}}))}
function restoreRouteLegs(legs) {
  if (!Array.isArray(legs)) return undefined;
  return legs.every(leg => ['network', 'direct'].includes(leg?.type)
    && Array.isArray(leg.coordinates) && leg.coordinates.length >= 2
    && leg.coordinates.every(validCoordinate)) ? legs : undefined;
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
      const legs = matchesSaved ? saved : points.slice(1).map((point, index) =>
        TrailRouting.routeLeg(points[index], point, data));
      segment.legs = legs;
      // Locally routed legs keep the requested points for profiles/export, but only the snapped section is solid.
      segment.network = legs.filter(leg => leg.type === 'network').map(leg =>
        data && !matchesSaved ? leg.coordinates.slice(1, -1) : leg.coordinates);
      segment.direct = legs.flatMap(leg => {
        if (leg.type === 'direct') return [leg.coordinates];
        if (!data || matchesSaved) return [];
        const first = leg.coordinates.slice(0, 2), last = leg.coordinates.slice(-2);
        return [first, last].filter(([a, b]) => !sameCoordinate(a, b));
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
  document.querySelector('#route-state').textContent =
    routingGraphs.has(selectedRegion?.id) ? (route.segments.some(segment => segment.legs?.some(leg => leg.type === 'direct')) ? 'Unsnapped legs are dashed' : 'Trail network ready') : routingRequests.has(selectedRegion?.id) ? 'Loading trail network…' : 'Trail network unavailable';
  for (const id of ['undo-route', 'clear-route']) {
    document.getElementById(id).disabled = !routePoints.length;
  }
  renderRouteStats();
}
document.querySelector('#add-waypoint').onclick=()=>setPlacement(placementMode==='add'?null:'add');
document.querySelector('#cancel-placement').onclick=()=>setPlacement(null);
function updateRoute() { recomputeAllRoutes(); }
function formatDistance(km){return unitSystem==='imperial'?`${(km*0.621371).toFixed(1)} mi`:`${km.toFixed(1)} km`}
function formatElevation(m){return unitSystem==='imperial'?`${Math.round(m*3.28084)} ft`:`${Math.round(m)} m`}
function routeLength(points){let d=0;for(let i=1;i<points.length;i++){const a=points[i-1],b=points[i],rad=Math.PI/180,lat1=a[1]*rad,lat2=b[1]*rad,dl=(b[1]-a[1])*rad,dlo=(b[0]-a[0])*rad,h=Math.sin(dl/2)**2+Math.cos(lat1)*Math.cos(lat2)*Math.sin(dlo/2)**2;d+=6371*2*Math.atan2(Math.sqrt(h),Math.sqrt(1-h))}return d}
function clearRoute() {
  setPlacement(null);
  routePoints = [];
  activeSegment().points = routePoints;
  renumberPointOrders();
  syncWaypointMarkers();
  renderWaypointList();
  updateRoute();
}

document.querySelector('#undo-route').onclick=()=>routePoints.length&&deleteRoutePoint(routePoints.at(-1).id);
document.querySelector('#clear-route').onclick=clearRoute;
document.querySelector('#units').addEventListener('change', event => {
  unitSystem = event.target.value === 'metric' ? 'metric' : 'imperial';
  try { localStorage.setItem('trailmap.units', unitSystem); } catch {}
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
try { for (const [key, value] of JSON.parse(localStorage.getItem('trailmap.elevationPoints.v1') || '[]')) {
  if (Number.isFinite(value)) pointElevationCache.set(key, value);
} } catch {}
const remoteRouteSamples = TrailElevation.createSampler(fetchRouteSamples, {
  cache: pointElevationCache,
  onCache(cache) { try { localStorage.setItem('trailmap.elevationPoints.v1', JSON.stringify([...cache])); } catch {} }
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
  for (const leg of segment.legs || []) {
    const length = routeLength(leg.coordinates) * 1000;
    const count = Math.max(2, Math.ceil(length / spacing) + 1);
    // Stable spacing keeps earlier sample positions reusable when appending a leg.
    for (let i = 0; i < count; i++) {
      const d = Math.min(length, i * spacing);
      const sample = coordinateSampleAtDistance([leg], d);
      if (sample && (!samples.length || offset + d > samples.at(-1).distance)) samples.push({...sample, distance: offset + d});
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
        try { localStorage.setItem('trailmap.elevationCache', JSON.stringify([...elevationCache])); } catch {}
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
function routeInterchange(route){return{format:'trailmap-route',version:1,route:{id:route.id,name:route.name,segments:route.segments.map(segment=>({id:segment.id,name:segment.name,color:segment.color,points:segment.points.map(({id,name,order,coordinates})=>({id,name,order,coordinates})),geometry:segmentGeometry(segment),elevation:{samples:(segment.profile?.samples||[]).map(sample=>({distanceMeters:Math.round(sample.distance*1000)/1000,elevationMeters:Number.isFinite(sample.elevation)?Math.round(sample.elevation*1000)/1000:null,coordinates:sample.coordinate? [...sample.coordinate]:undefined})),gainMeters:segment.profile?.stats?.gain??null,lossMeters:segment.profile?.stats?.loss??null,distanceMeters:Math.round((segment.distance||0)*1000)/1000},visible:!segment.hidden})),pins:pins.map(pin=>({id:pin.id,name:pin.name||pinIcons.get(pin.icon)[1],icon:pin.icon,coordinates:[...pin.coordinate]}))}}}
const safeFileName=value=>value.replace(/[^a-z0-9_-]+/gi,'-').replace(/^-|-$/g,'')||'trailmap-route';
document.querySelector('#export-route-json').onclick=()=>{const route=activeRoute();downloadText(`${safeFileName(route.name)}.trailmap-route.json`,'application/json',JSON.stringify(routeInterchange(route),null,2));toastMessage('TrailMap route export saved')};
document.querySelector('#export-route-gpx').onclick=()=>{const route=activeRoute(),escape=value=>String(value).replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');const controlPoints=route.segments.flatMap(segment=>segment.points.map(point=>`<wpt lat="${point.coordinates[1]}" lon="${point.coordinates[0]}"><name>${escape(point.name||`Point ${point.order}`)}</name><desc>${escape(segment.name)} · Route control point ${point.order}</desc><type>TrailMap route point</type></wpt>`)).join('');const tracks=route.segments.map(segment=>{const geometry=segmentGeometry(segment);let distance=0;const points=geometry.map((coordinate,index)=>{if(index)distance+=routeLength([geometry[index-1],coordinate])*1000;const sample=segment.profile?.samples?sampleAtDistance(segment.profile.samples,distance):null;return{coordinate,elevation:sample?.elevation}});return`<trk><name>${escape(segment.name)}</name><extensions><trailmap:color>${segment.color}</trailmap:color></extensions><trkseg>${points.map(point=>`<trkpt lat="${point.coordinate[1]}" lon="${point.coordinate[0]}">${Number.isFinite(point.elevation)?`<ele>${point.elevation}</ele>`:''}</trkpt>`).join('')}</trkseg></trk>`}).join('');const pinWaypoints=pins.map(pin=>`<wpt lat="${pin.coordinate[1]}" lon="${pin.coordinate[0]}"><name>${escape(pin.name||pinIcons.get(pin.icon)[1])}</name><sym>${escape(pin.icon)}</sym><type>TrailMap map pin</type></wpt>`).join('');const xml=`<?xml version="1.0" encoding="UTF-8"?><gpx version="1.1" creator="TrailMap" xmlns="http://www.topografix.com/GPX/1/1" xmlns:trailmap="https://trailmap.local/schema/1"><metadata><name>${escape(route.name)}</name></metadata>${controlPoints}${pinWaypoints}${tracks}</gpx>`;downloadText(`${safeFileName(route.name)}.gpx`,'application/gpx+xml',xml);toastMessage('GPX track export saved')};

const sampleAtDistance = TrailElevation.sampleAtDistance;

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
      let priorEndpoint = null;
      for (const {segment,offset} of segments) {
        ctx.strokeStyle = segment.color;
        ctx.lineWidth = route.id === activeRouteId ? 3 : 2;
        ctx.beginPath();
        let connected = false;
        for (const sample of segment.profile.samples) {
          if (!Number.isFinite(sample.elevation)) { connected = false; continue; }
          const x = xAt(offset + sample.distance), y = yAt(sample.elevation);
          if (connected) ctx.lineTo(x, y);
          else {
            const boundaryMatch = priorEndpoint && Math.abs(priorEndpoint.x - x) <= 1 && sample.distance <= 1 && sample.coordinate && priorEndpoint.coordinate &&
              routeLength([priorEndpoint.coordinate, sample.coordinate]) * 1000 <= 20;
            if (boundaryMatch) {
              ctx.moveTo(priorEndpoint.x, priorEndpoint.y);
              ctx.lineTo(x, y);
            } else ctx.moveTo(x, y);
            connected = true;
          }
          priorEndpoint = {x, y, coordinate: sample.coordinate};
        }
        ctx.stroke();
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
      ctx.fillStyle = segment.color;
      ctx.beginPath();
      ctx.arc(x, yAt(sample.elevation), 4, 0, 2 * Math.PI);
      ctx.fill();
      const value = document.createElement('span');
      value.textContent = activeRoute().name + ' · ' + segment.name + ' ' + formatElevation(sample.elevation);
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
document.querySelector('#zoom-in').onclick=()=>map.zoomIn();document.querySelector('#zoom-out').onclick=()=>map.zoomOut();document.querySelector('#north-up').onclick=()=>map.getTerrain()?map.resetNorth():map.resetNorthPitch();document.querySelector('#locate-btn').onclick=()=>selectRegion(regions[0],regionList.querySelector('.region-card'));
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
  mapControls?.resetTerrain();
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
