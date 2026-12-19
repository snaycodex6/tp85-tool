'use strict';
// Each icon shares a 24-point outline grid and inherits the control's color.
const symbols = {
  usb: 'M12 19V3m-3 3 3-3 3 3M5 10v3l7 4m7-7v2l-7 3M7 9a2 2 0 1 1-4 0 2 2 0 1 1 4 0M17 6h4v4h-4zM14 20a2 2 0 1 1-4 0 2 2 0 1 1 4 0',
  network: 'M9 3h6v5H9zM3 16h6v5H3zM15 16h6v5h-6zM12 8v4m-6 4v-4h12v4',
  ethernet: 'M3 5h18v13H3zM6 9h12v5h-3v2H9v-2H6zM9 9v2m3-2v2m3-2v2',
  wifi: 'M2 8q10-9 20 0M5.5 12q6.5-6 13 0m-9.5 4q3-3 6 0m-2.4 3.6a.6.6 0 1 1-1.2 0 .6.6 0 1 1 1.2 0',
  refresh: 'M20.5 10A8.6 8.6 0 0 0 6 5.7L3 9m0-5v5h5m-4.5 5A8.6 8.6 0 0 0 18 18.3l3-3.3m0 5v-5h-5',
  print: 'M6 8V3h12v5M6 17H4q-2 0-2-2v-5q0-2 2-2h16q2 0 2 2v5q0 2-2 2h-2M6 14h12v7H6zM17 11h1',
  tools: 'M4 6h4m4 0h8M4 12h10m4 0h2M4 18h2m4 0h10M12 6a2 2 0 1 1-4 0 2 2 0 1 1 4 0M18 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0M10 18a2 2 0 1 1-4 0 2 2 0 1 1 4 0',
  history: 'M3 4v5h5m-5 0a9.3 9.3 0 1 1 .8 8M12 7v5l3 2',
  info: 'M21.5 12a9.5 9.5 0 1 1-19 0 9.5 9.5 0 1 1 19 0M12 11v5m0-9v.4',
  x: 'M6 6l12 12M6 18 18 6',
  scan: 'M18 10.5A7.5 7.5 0 1 1 3 10.5a7.5 7.5 0 1 1 15 0Zm-2.3 5.3L21 21',
  down: 'm6 9 6 6 6-6',
  lock: 'M6 10h12q2 0 2 2v7q0 2-2 2H6q-2 0-2-2v-7q0-2 2-2M7 10V7a5 5 0 0 1 10 0v3M12 14v3',
  eye: 'M2 12Q12-3 22 12 12 27 2 12Zm13 0a3 3 0 1 1-6 0 3 3 0 1 1 6 0',
  hidden: 'm3 3 18 18M10 5q6-1 12 7l-3 4M6 6q-3 3-4 6 6 10 15 6m-7-8a3 3 0 0 0 4 4',
  save: 'M5 3h11l5 5v11q0 2-2 2H5q-2 0-2-2V5q0-2 2-2M7 3v6h9V3M7 21v-7h10v7',
  shield: 'M12 2q-4 3-8 3v6q0 7 8 11 8-4 8-11V5q-4 0-8-3Zm-3.5 9 2.5 2.5 5-5',
  check: 'm5 12 5 5L20 6',
  hotspot: 'M14 12a2 2 0 1 1-4 0 2 2 0 1 1 4 0M8 7a6.5 6.5 0 0 0 0 10m8-10a6.5 6.5 0 0 1 0 10M5 4a10.5 10.5 0 0 0 0 16M19 4a10.5 10.5 0 0 1 0 16',
  code: 'm8 7-5 5 5 5m8-10 5 5-5 5M14 4l-4 16',
  copy: 'M8 8h13v13H8zM15 5V3H3v12h2',
  signal: 'M4 20v-4m5.3 4v-8m5.4 8V8M20 20V4'
};
function icon(name) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  const path = document.createElementNS(svg.namespaceURI, 'path');
  path.setAttribute('d', symbols[name]);
  svg.append(path);
  return svg;
}
document.querySelectorAll('[data-icon]').forEach(node => node.replaceWith(icon(node.dataset.icon)));
