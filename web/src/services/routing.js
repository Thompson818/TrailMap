const TrailRouting = (() => {
  const CELL = 0.002;
  const SNAP_METERS = 250;
  const DEG_METERS = 111195;
  const RADIANS = Math.PI / 180;
  const cell = value => Math.floor(value / CELL);
  const key = (x, y) => `${x},${y}`;

  function createGraph({nodes: rawNodes, edges}) {
    const nodes = rawNodes.map(([lon, lat]) => [lon / 1e6, lat / 1e6]);
    const adjacency = Array.from({length: nodes.length}, () => []);
    const cells = new Map();
    for (const edge of edges) {
      const [a, b, flags, meters] = edge;
      const u = nodes[a], v = nodes[b];
      if (!u || !v || a === b || !flags || !(meters > 0)) continue;
      if (flags & 1) adjacency[a].push([b, meters]);
      if (flags & 2) adjacency[b].push([a, meters]);
      for (let x = cell(Math.min(u[0], v[0])); x <= cell(Math.max(u[0], v[0])); x++) {
        for (let y = cell(Math.min(u[1], v[1])); y <= cell(Math.max(u[1], v[1])); y++) {
          const id = key(x, y);
          if (!cells.has(id)) cells.set(id, []);
          cells.get(id).push(edge);
        }
      }
    }
    return {nodes, adjacency, cells};
  }

  function snap(point, graph) {
    const [lon, lat] = point;
    const scale = Math.max(0.1, Math.cos(lat * RADIANS));
    const dx = SNAP_METERS / (DEG_METERS * scale), dy = SNAP_METERS / DEG_METERS;
    const edges = new Set();
    for (let x = cell(lon - dx); x <= cell(lon + dx); x++) {
      for (let y = cell(lat - dy); y <= cell(lat + dy); y++) {
        for (const edge of graph.cells.get(key(x, y)) || []) edges.add(edge);
      }
    }
    let nearest = null, best = SNAP_METERS ** 2;
    for (const edge of edges) {
      const [a, b] = edge;
      const u = graph.nodes[a], v = graph.nodes[b];
      const x = (u[0] - lon) * scale * DEG_METERS, y = (u[1] - lat) * DEG_METERS;
      const vx = (v[0] - u[0]) * scale * DEG_METERS, vy = (v[1] - u[1]) * DEG_METERS;
      const lengthSquared = vx * vx + vy * vy;
      if (!lengthSquared) continue;
      const fraction = Math.min(1, Math.max(0, -(x * vx + y * vy) / lengthSquared));
      const distance = (x + fraction * vx) ** 2 + (y + fraction * vy) ** 2;
      if (distance >= best) continue;
      best = distance;
      nearest = {edge, fraction, point: [u[0] + fraction * (v[0] - u[0]), u[1] + fraction * (v[1] - u[1])]};
    }
    return nearest;
  }

  class MinHeap {
    constructor() { this.a = []; }
    push(item) {
      const a = this.a;
      a.push(item);
      let i = a.length - 1;
      while (i) {
        const p = (i - 1) >> 1;
        if (a[p][0] <= item[0]) break;
        a[i] = a[p];
        i = p;
      }
      a[i] = item;
    }
    pop() {
      const a = this.a;
      const top = a[0], last = a.pop();
      if (!a.length) return top;
      let i = 0;
      while (2 * i + 1 < a.length) {
        let child = 2 * i + 1;
        if (child + 1 < a.length && a[child + 1][0] < a[child][0]) child++;
        if (last[0] <= a[child][0]) break;
        a[i] = a[child];
        i = child;
      }
      a[i] = last;
      return top;
    }
  }

  function routeLeg(start, end, graph) {
    const direct = {type: 'direct', coordinates: [start, end]};
    if (!graph) return direct;
    const from = snap(start, graph), to = snap(end, graph);
    if (!from || !to) return direct;
    const [a, b, flags, meters] = from.edge;
    const [c, d, endFlags, endMeters] = to.edge;
    const x = from.fraction, y = to.fraction;
    const costs = new Map(), previous = new Map(), goals = new Map();
    const queue = new MinHeap();
    const seed = (node, cost) => { costs.set(node, cost); queue.push([cost, node]); };
    if (x === 0 || flags & 2) seed(a, x * meters);
    if (x === 1 || flags & 1) seed(b, (1 - x) * meters);
    if (y === 0 || endFlags & 1) goals.set(c, y * endMeters);
    if (y === 1 || endFlags & 2) goals.set(d, (1 - y) * endMeters);
    const sameEdge = from.edge === to.edge && (x === y || (x < y ? flags & 1 : flags & 2));
    let best = sameEdge ? Math.abs(x - y) * meters : Infinity;
    let target;
    while (queue.a.length) {
      const [cost, node] = queue.pop();
      if (cost !== costs.get(node)) continue;
      if (cost >= best) break;
      const total = cost + (goals.get(node) ?? Infinity);
      if (total < best) { best = total; target = node; }
      for (const [next, weight] of graph.adjacency[node]) {
        const nextCost = cost + weight;
        if (nextCost >= (costs.get(next) ?? Infinity) || nextCost >= best) continue;
        costs.set(next, nextCost);
        previous.set(next, node);
        queue.push([nextCost, next]);
      }
    }
    if (!Number.isFinite(best)) return direct;
    const path = [];
    for (let node = target; node !== undefined; node = previous.get(node)) path.push(graph.nodes[node]);
    path.reverse();
    return {type: 'network', coordinates: [start, from.point, ...path, to.point, end]};
  }

  return {createGraph, routeLeg};
})();
if (typeof module !== 'undefined') module.exports = TrailRouting;
