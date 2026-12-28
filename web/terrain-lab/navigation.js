(() => {
  const editor = document.querySelector('#lab-editor');
  const editorToggle = document.querySelector('#lab-editor-toggle');
  const camera = document.querySelector('#lab-camera-pad');
  const cameraToggle = document.querySelector('#lab-camera-toggle');
  const compass = document.querySelector('#lab-compass');
  const reduceMotion = matchMedia('(prefers-reduced-motion: reduce)');
  const flyOptions = () => ({duration: reduceMotion.matches ? 0 : 220});
  function showCamera(open) {
    camera.hidden = !open;
    cameraToggle.setAttribute('aria-expanded', String(open));
  }
  editorToggle.onclick = () => {
    editor.hidden = !editor.hidden;
    editorToggle.setAttribute('aria-expanded', String(!editor.hidden));
    map.resize();
  };
  cameraToggle.onclick = () => showCamera(camera.hidden);
  camera.querySelectorAll('[data-map-pan]').forEach(button => {
    button.onclick = () => map.panBy(button.dataset.mapPan.split(',').map(Number), flyOptions());
  });
  const ROTATE_STEP = 15;
  document.querySelector('#rotate-left').onclick = () =>
    map.rotateTo(map.getBearing() - ROTATE_STEP, flyOptions());
  document.querySelector('#rotate-right').onclick = () =>
    map.rotateTo(map.getBearing() + ROTATE_STEP, flyOptions());
  document.querySelector('#lab-frame').onclick = () => {
    if (!selectedRegion) return;
    const [west, south, east, north] = COVERAGE_FOOTPRINTS[selectedRegion.id];
    exitLab3D();
    map.fitBounds([[west, south], [east, north]], {padding: 45, bearing: 0, ...flyOptions()});
  };
  map.on('rotate', () => { compass.style.transform = `rotate(${-map.getBearing()}deg)`; });
  document.addEventListener('keydown', event => {
    if (event.key === 'Escape' && !camera.hidden) {
      showCamera(false);
      cameraToggle.focus();
    }
  });
})();
