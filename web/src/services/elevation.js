/* Shared browser/Node elevation primitives. Distances are metres. */
(function(root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  else root.TrailElevation = api;
})(typeof globalThis !== 'undefined' ? globalThis : this, function() {
  function interpolate(a, b, t) {
    if (!a || !b) return null;
    const delta = ((b[0] - a[0] + 540) % 360) - 180;
    return [((a[0] + delta * t + 540) % 360) - 180, a[1] + (b[1] - a[1]) * t];
  }
  function sampleAtDistance(samples, distance) {
    if (!samples.length || !Number.isFinite(distance) || distance < samples[0].distance || distance > samples.at(-1).distance) return null;
    let lo = 0, hi = samples.length - 1;
    while (lo < hi) { const mid = (lo + hi) >> 1; if (samples[mid].distance < distance) lo = mid + 1; else hi = mid; }
    const next = samples[lo];
    if (lo === 0 || Math.abs(next.distance - distance) < 1e-7) return Number.isFinite(next.elevation) ? {...next, distance} : null;
    const previous = samples[lo - 1];
    if (!Number.isFinite(previous.elevation) || !Number.isFinite(next.elevation)) return null;
    const t = (distance - previous.distance) / (next.distance - previous.distance);
    return {distance, elevation: previous.elevation + (next.elevation - previous.elevation) * t,
      coordinate: interpolate(previous.coordinate, next.coordinate, t)};
  }
  function profileHit(route, distance) {
    let offset = 0;
    for (let index = 0; index < route.segments.length; index++) {
      const segment = route.segments[index], length = (segment.distance || 0) * 1000;
      const start = offset; offset += length;
      // A shared boundary belongs to the following segment, except at the route end.
      if (distance < start || distance > offset || (distance === offset && route.segments.slice(index + 1).some(item => item.distance > 0))) continue;
      if (!length) continue;
      if (segment.hidden) return null;
      const sample = sampleAtDistance(segment.profile?.samples || [], distance - start);
      return sample ? {segment, sample, offset: start} : null;
    }
    return null;
  }
  function createSampler(fetchBatch, {cache = new Map(), batchSize = 40, concurrency = 3, limit = 6000, onCache = () => {}} = {}) {
    const pending = new Map(), queue = [];
    let active = 0;
    const keyOf = point => '3dep-bilinear-v1:' + point.map(value => value.toFixed(7)).join(',');
    function pump() {
      while (active < concurrency && queue.length) {
        const job = queue.shift(); active++;
        Promise.resolve().then(() => fetchBatch(job.map(item => item.sample))).then(results => {
          job.forEach((item, index) => {
            const value = results[index]?.elevation;
            if (Number.isFinite(value)) cache.set(item.key, value);
            item.resolve(Number.isFinite(value) ? value : null);
          });
          while (cache.size > limit) cache.delete(cache.keys().next().value);
          onCache(cache);
        }).catch(error => job.forEach(item => item.reject(error))).finally(() => {
          job.forEach(item => pending.delete(item.key)); active--; pump();
        });
      }
    }
    return async function sample(samples) {
      const missing = [];
      const waits = samples.map(point => {
        const key = keyOf(point.coordinate);
        if (cache.has(key)) return Promise.resolve(cache.get(key));
        if (!pending.has(key)) {
          let resolve, reject;
          const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
          pending.set(key, promise); missing.push({key, sample: point, resolve, reject});
        }
        return pending.get(key);
      });
      for (let index = 0; index < missing.length; index += batchSize) queue.push(missing.slice(index, index + batchSize));
      pump();
      const values = await Promise.all(waits);
      return samples.map((point, index) => ({...point, elevation: values[index]}));
    };
  }
  return {interpolate, sampleAtDistance, profileHit, createSampler};
});
