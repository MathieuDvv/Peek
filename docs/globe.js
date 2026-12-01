const globe = document.querySelector(".globe");
const canvas = globe.querySelector("canvas");
const context = canvas.getContext("2d");

if (context) {
  globe.hidden = false;
  document.querySelector(".globe-fallback").hidden = true;

  // Match the native Peek globe's Bayer grid, lighting and 26-second turn.
  const bayer = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
    .map(value => (value + 0.5) / 16);
  const chrome = ["#fff", "#9a9da3", "#f4f5f7", "#55585e", "#d6d8dc"];
  const stops = [0, 0.3, 0.5, 0.72, 1];
  const turn = 2 * Math.PI;
  const gridStep = Math.PI / 7;
  const motion = matchMedia("(prefers-reduced-motion: reduce)");
  let points = [];
  let size = 0;
  let radius = 0;
  let phase = 0;
  let previousFrame = null;
  let frame = null;
  let paused = motion.matches;

  function gridDistance(angle) {
    return Math.abs(((angle / gridStep % 1 + 1.5) % 1) - 0.5);
  }

  function draw() {
    const cosine = Math.cos(phase);
    const sine = Math.sin(phase);
    context.clearRect(0, 0, size, size);
    context.beginPath();

    for (const point of points) {
      const longitude = Math.atan2(point.nx * cosine - point.z * sine, point.nx * sine + point.z * cosine);
      const onGrid = gridDistance(longitude) < point.longitudeWidth;
      const tone = Math.max(point.shade, onGrid ? 0.95 : 0) * point.fade;

      if (tone > point.threshold) {
        context.moveTo(point.x + radius, point.y);
        context.arc(point.x, point.y, radius, 0, turn);
      }
    }

    context.fill();
  }

  function resize() {
    size = globe.clientWidth;
    const scale = Math.min(devicePixelRatio || 1, 3);
    canvas.width = canvas.height = Math.round(size * scale);
    context.setTransform(scale, 0, 0, scale, 0, 0);

    const gradient = context.createLinearGradient(0.15 * size, 0.1 * size, 0.85 * size, 0.9 * size);
    chrome.forEach((color, i) => gradient.addColorStop(stops[i], color));
    context.fillStyle = gradient;

    const cells = Math.max(12, Math.floor(size / 3));
    const cell = size / cells;
    radius = (cell - Math.max(0.6, cell * 0.18)) / 2;
    points = [];

    for (let row = 0; row < cells; row++) {
      const ny = ((row + 0.5) * 2 / cells - 1) * 1.04;
      const latitude = Math.asin(ny);
      const parallel = gridDistance(latitude) < 0.11;
      const longitudeWidth = 0.132 / Math.max(0.25, Math.cos(latitude));
      const fade = 1 - (ny + 1) * 0.275;

      for (let column = 0; column < cells; column++) {
        const nx = ((column + 0.5) * 2 / cells - 1) * 1.04;
        const squared = nx * nx + ny * ny;
        if (squared > 1) continue;
        const z = Math.sqrt(1 - squared);
        const light = Math.max(0, -0.45 * nx - 0.55 * ny + 0.7 * z);
        points.push({
          x: (column + 0.5) * cell,
          y: (row + 0.5) * cell,
          nx, z, longitudeWidth, fade,
          shade: Math.max(light * 0.55, parallel ? 0.95 : 0, squared > 0.93 ? 0.9 : 0),
          threshold: bayer[(row & 3) * 4 + (column & 3)]
        });
      }
    }

    draw();
  }

  function animate(now) {
    if (previousFrame === null) previousFrame = now;
    const elapsed = now - previousFrame;
    if (elapsed >= 32) {
      phase = (phase - elapsed * turn / 26_000) % turn;
      previousFrame = now;
      draw();
    }
    frame = requestAnimationFrame(animate);
  }

  function updatePlayback() {
    const label = paused ? "Play globe rotation" : "Pause globe rotation";
    globe.setAttribute("aria-label", label);
    globe.title = label;

    if (frame !== null) cancelAnimationFrame(frame);
    frame = null;
    previousFrame = null;
    if (!paused && !document.hidden) frame = requestAnimationFrame(animate);
  }

  globe.addEventListener("click", () => {
    paused = !paused;
    updatePlayback();
  });
  motion.addEventListener("change", event => {
    paused = event.matches;
    updatePlayback();
  });
  document.addEventListener("visibilitychange", updatePlayback);
  new ResizeObserver(resize).observe(globe);
  resize();
  updatePlayback();
}
