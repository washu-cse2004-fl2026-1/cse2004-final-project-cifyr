// The notebook switch (InkblotTransition.swift + Inkblot.metal): the old page is frozen, its ink lifts off from the
// top-right corner like watercolor and the new notebook shows behind the wash. WebGL fragment shader ported from the
// Metal one; timing from InkblotMath (motion.js). Reduce Motion gets a 120 ms crossfade instead.

import { inkblot as math, reducedMotion } from "./motion.js";
import { graphite } from "./palette.js";
import { defaultGrain, dpr, paperGrainTile } from "./texture.js";

const vertex = `
attribute vec2 a_pos;
varying vec2 v_uv;
void main() {
  v_uv = a_pos * 0.5 + 0.5;
  gl_Position = vec4(a_pos, 0.0, 1.0);
}`;

const fragment = `
precision highp float;
uniform sampler2D u_tex;
uniform vec2 u_size;
uniform float u_scale;
uniform float u_front, u_band, u_warp, u_progress, u_seed, u_corner, u_tide, u_solid;

vec2 hash2(vec2 p, float seed) {
  p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3))) + seed * 17.13;
  return -1.0 + 2.0 * fract(sin(p) * 43758.5453);
}
float gnoise(vec2 p, float seed) {
  vec2 i = floor(p);
  vec2 f = fract(p);
  vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
  float a = dot(hash2(i, seed), f);
  float b = dot(hash2(i + vec2(1.0, 0.0), seed), f - vec2(1.0, 0.0));
  float c = dot(hash2(i + vec2(0.0, 1.0), seed), f - vec2(0.0, 1.0));
  float d = dot(hash2(i + vec2(1.0, 1.0), seed), f - vec2(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}
// Metal's float2x2(0.8, -0.6, 0.6, 0.8) and GLSL's mat2 both fill columns first.
float fbm(vec2 p, float seed, int octaves) {
  mat2 rot = mat2(0.8, -0.6, 0.6, 0.8);
  float sum = 0.0;
  float amp = 0.5;
  for (int i = 0; i < 3; i++) {
    if (i >= octaves) break;
    sum += amp * gnoise(p, seed + float(i) * 3.1);
    p = rot * p * 2.03 + 1.7;
    amp *= 0.45;
  }
  return sum;
}
vec2 cornerUV(vec2 uv, float corner) {
  if (corner < 0.5) return vec2(1.0 - uv.x, uv.y);
  if (corner < 1.5) return uv;
  if (corner < 2.5) return vec2(uv.x, 1.0 - uv.y);
  return vec2(1.0 - uv.x, 1.0 - uv.y);
}
vec4 sampleAt(vec2 position) {
  return texture2D(u_tex, clamp(position / u_size, 0.0, 1.0));
}
void main() {
  // Points with the origin top-left, as SwiftUI's position is.
  vec2 position = vec2(gl_FragCoord.x, u_size.y * u_scale - gl_FragCoord.y) / u_scale;
  vec2 size = u_size;
  vec2 uv = position / max(size, vec2(1.0));
  vec2 c = cornerUV(uv, u_corner);
  vec2 wh2 = size * size;
  float d = (c.x * wh2.x + c.y * wh2.y) / max(wh2.x + wh2.y, 1.0);
  if (d > u_front + u_band + u_warp + 0.01) { gl_FragColor = sampleAt(position); return; }
  if (d < u_front - u_warp - 0.01 && u_solid <= 0.0) { gl_FragColor = vec4(0.0); return; }
  float taper = smoothstep(0.0, 0.06, d) * smoothstep(1.0, 0.94, d);
  float minDim = max(min(size.x, size.y), 1.0);
  vec2 q = position / minDim;
  vec2 sweep = normalize(vec2(u_corner < 0.5 || u_corner > 2.5 ? -size.x : size.x, u_corner < 1.5 ? size.y : -size.y) + 0.0001);
  vec2 acrossDir = vec2(-sweep.y, sweep.x);
  float t = u_progress;
  vec2 w = vec2(fbm(q * 1.2 + vec2(0.0, t * 0.2), u_seed, 2), fbm(q * 1.2 + vec2(5.2, 1.3 - t * 0.2), u_seed + 9.0, 2));
  float field = d + u_warp * taper * 1.4 * fbm(q * 1.6 + w * 1.2, u_seed + 21.0, 3);
  float s = (field - u_front) / max(u_band, 0.0001);
  if (s >= 1.0) { gl_FragColor = sampleAt(position); return; }
  float mottle = fbm(q * 5.0 + w * 2.0, u_seed + 33.0, 3);
  float lift = pow(clamp(1.0 - s, 0.0, 1.0), exp2(mottle * 1.2));
  vec2 drift = sweep * lift * 5.0;
  vec2 spread = acrossDir * lift * 1.5;
  vec4 old = (sampleAt(position - drift) * 2.0 + sampleAt(position - drift + spread) + sampleAt(position - drift - spread)) * 0.25;
  vec3 paper = vec3(0.973, 0.976, 0.976);
  vec3 rgb = mix(old.rgb, paper, smoothstep(0.0, 0.75, lift) * 0.92);
  float wet = (1.0 - smoothstep(0.6, 1.0, s)) * smoothstep(-0.2, 0.3, s);
  rgb = mix(rgb, vec3(0.86, 0.885, 0.9), wet * 0.10);
  float rim = s - 0.9 - mottle * 0.04;
  float tideLine = smoothstep(-0.12, 0.0, rim) * (1.0 - smoothstep(0.0, 0.05, rim)) * u_tide;
  rgb = mix(rgb, vec3(0.70, 0.72, 0.74), tideLine * 0.16);
  float alpha = max(1.0 - smoothstep(0.55, 0.95, lift), u_solid);
  gl_FragColor = vec4(rgb * alpha, alpha);
}`;

function compile(gl, type, source) {
  const shader = gl.createShader(type);
  gl.shaderSource(shader, source);
  gl.compileShader(shader);
  if (!gl.getShaderParameter(shader, gl.COMPILE_STATUS)) throw new Error(`Inkblot shader didn't compile: ${gl.getShaderInfoLog(shader)}`);
  return shader;
}

// The frame on screen now, as a canvas: the desk, then each page's paper and ink where they sit.
export function snapshotEditor(root) {
  if (!root || typeof document === "undefined") return null;
  const rect = root.getBoundingClientRect();
  if (!(rect.width > 0)) return null;
  const scale = dpr();
  const canvas = document.createElement("canvas");
  canvas.width = Math.round(rect.width * scale);
  canvas.height = Math.round(rect.height * scale);
  const ctx = canvas.getContext("2d");
  if (!ctx) return null;
  ctx.scale(scale, scale);
  ctx.fillStyle = graphite.shell;
  ctx.fillRect(0, 0, rect.width, rect.height);
  const tile = paperGrainTile();
  if (tile) {
    const pattern = ctx.createPattern(tile, "repeat");
    pattern?.setTransform?.(new DOMMatrix().scale(0.5));
    ctx.globalAlpha = defaultGrain;
    ctx.fillStyle = pattern;
    ctx.fillRect(0, 0, rect.width, rect.height);
    ctx.globalAlpha = 1;
  }
  for (const page of root.querySelectorAll(".page")) {
    const r = page.getBoundingClientRect();
    if (r.bottom < rect.top || r.top > rect.bottom) continue;
    const x = r.left - rect.left, y = r.top - rect.top;
    const z = r.width / page.offsetWidth || 1;
    ctx.fillStyle = "rgba(58, 58, 58, 0.16)";
    ctx.fillRect(x + 1.5 * z, y + 2.5 * z, r.width, r.height);
    ctx.fillStyle = graphite.paper;
    ctx.fillRect(x, y, r.width, r.height);
    for (const c of page.querySelectorAll("canvas")) if (c.width > 1) ctx.drawImage(c, x, y, r.width, r.height);
    ctx.strokeStyle = graphite.pageEdge;
    ctx.lineWidth = Math.max(0.5, z);
    ctx.strokeRect(x + 0.5 * z, y + 0.5 * z, r.width - z, r.height - z);
  }
  for (const c of root.querySelectorAll(".canvas-surface")) ctx.drawImage(c, 0, 0, rect.width, rect.height);
  return canvas;
}

// One transition at a time, hosted by whichever editor is mounted (the canvas moves to the new one on a switch).
export class InkblotController {
  constructor() {
    this.canvas = typeof document === "undefined" ? null : document.createElement("canvas");
    if (this.canvas) this.canvas.className = "inkblot";
    this.active = false;
  }

  cover(snapshot, { corner = 0 } = {}) {
    if (!this.canvas || !snapshot) return false;
    this.stop();
    this.crossfade = reducedMotion();
    this.snapshot = snapshot;
    this.seed = Math.random() * 97;
    this.corner = corner;
    this.progress = this.crossfade ? 0 : math.entryProgress;
    this.solid = 1;
    this.swapPending = true;
    this.heldFor = 0;
    this.settleFrames = 0;
    this.duration = (this.crossfade ? math.reducedDuration : math.duration) / 1000;
    if (!this.crossfade && !this.setupGL()) this.crossfade = true;
    this.canvas.style.display = "block";
    this.active = true;
    console.info("inkblot covering the old notebook", { crossfade: this.crossfade, seed: Math.round(this.seed) });
    this.draw();
    this.last = null;
    this.raf = requestAnimationFrame((t) => this.tick(t));
    return true;
  }

  setupGL() {
    try {
      const canvas = this.canvas;
      canvas.width = this.snapshot.width;
      canvas.height = this.snapshot.height;
      const gl = this.gl ?? canvas.getContext("webgl", { premultipliedAlpha: true, alpha: true });
      if (!gl) return false;
      if (!this.program) {
        const program = gl.createProgram();
        gl.attachShader(program, compile(gl, gl.VERTEX_SHADER, vertex));
        gl.attachShader(program, compile(gl, gl.FRAGMENT_SHADER, fragment));
        gl.linkProgram(program);
        if (!gl.getProgramParameter(program, gl.LINK_STATUS)) throw new Error(`Inkblot program didn't link: ${gl.getProgramInfoLog(program)}`);
        const buffer = gl.createBuffer();
        gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
        gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 1, -1, -1, 1, 1, 1]), gl.STATIC_DRAW);
        this.program = program;
        this.texture = gl.createTexture();
      }
      this.gl = gl;
      gl.useProgram(this.program);
      const loc = gl.getAttribLocation(this.program, "a_pos");
      gl.enableVertexAttribArray(loc);
      gl.vertexAttribPointer(loc, 2, gl.FLOAT, false, 0, 0);
      gl.bindTexture(gl.TEXTURE_2D, this.texture);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.LINEAR);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
      gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
      gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, this.snapshot);
      gl.viewport(0, 0, canvas.width, canvas.height);
      return true;
    } catch (err) {
      console.error("inkblot WebGL failed; crossfading instead", { err });
      return false;
    }
  }

  draw() {
    const scale = dpr();
    if (this.crossfade) {
      const canvas = this.canvas;
      if (canvas.width !== this.snapshot.width) {
        canvas.width = this.snapshot.width;
        canvas.height = this.snapshot.height;
      }
      const ctx = canvas.getContext("2d");
      ctx?.clearRect(0, 0, canvas.width, canvas.height);
      ctx?.drawImage(this.snapshot, 0, 0);
      canvas.style.opacity = String(1 - this.progress);
      return;
    }
    const gl = this.gl;
    const u = (name) => gl.getUniformLocation(this.program, name);
    gl.uniform2f(u("u_size"), this.snapshot.width / scale, this.snapshot.height / scale);
    gl.uniform1f(u("u_scale"), scale);
    gl.uniform1f(u("u_front"), math.frontAt(this.progress));
    gl.uniform1f(u("u_band"), math.bandAt(this.progress));
    gl.uniform1f(u("u_warp"), math.warp);
    gl.uniform1f(u("u_progress"), this.progress);
    gl.uniform1f(u("u_seed"), this.seed);
    gl.uniform1f(u("u_corner"), this.corner);
    gl.uniform1f(u("u_tide"), math.tideAt(this.progress));
    gl.uniform1f(u("u_solid"), Math.min(Math.max(this.solid, 0), 1));
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.drawArrays(gl.TRIANGLE_STRIP, 0, 4);
  }

  // The new notebook is in: two frames for it to lay out, then the ink lets go.
  swapDone() {
    if (!this.swapPending) return;
    console.info("inkblot swap done", { heldFor: Math.round(this.heldFor * 1000) });
    this.swapPending = false;
    this.settleFrames = 2;
  }

  tick(now) {
    if (!this.active) return;
    const last = this.last;
    this.last = now;
    this.raf = requestAnimationFrame((t) => this.tick(t));
    if (last === null) return;
    // A stall mustn't be spent in one frame, or the front jumps across the page.
    const dt = Math.min(Math.max(0, (now - last) / 1000), 1 / 30);
    const hold = this.crossfade ? 0 : math.holdProgress;
    if (this.swapPending) {
      const next = Math.min(this.progress + dt / this.duration, Math.max(hold, this.progress));
      if (next >= hold) {
        this.heldFor += dt;
        if (this.heldFor > math.swapTimeout / 1000) {
          console.error("inkblot swap didn't report back; sweeping anyway", { heldFor: this.heldFor });
          this.swapDone();
        }
      }
      this.progress = next;
      this.draw();
      return;
    }
    if (this.settleFrames > 0) {
      this.settleFrames--;
      return;
    }
    this.solid = Math.max(0, this.solid - dt / (math.solidRelease / 1000));
    const next = this.progress + dt / this.duration;
    if (next >= 1) {
      this.finish();
      return;
    }
    this.progress = next;
    this.draw();
  }

  // The Pencil coming down mid-sweep finishes it at once.
  cancel() {
    if (this.active) this.finish();
  }

  finish() {
    this.stop();
    this.active = false;
    if (this.canvas) {
      this.canvas.style.display = "none";
      this.canvas.style.opacity = "";
    }
    this.snapshot = null;
  }

  stop() {
    cancelAnimationFrame(this.raf);
  }
}
