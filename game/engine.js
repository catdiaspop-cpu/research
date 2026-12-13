// ПАЛАТА 7 — WebGPU renderer with a WebGL fallback.
//
// Engine-agnostic scene representation:
// - Meshes carry the CPU geometry ({positions, normals, uvs, indices}) and a
//   texture holder object, so the scene can be rebuilt on a different backend.
// - createTexture() returns a holder {kind:'canvas', canvas} — the same
//   holder is used by the WebGPU path (→ GPUTexture) and the WebGL path
//   (→ THREE.CanvasTexture).
// - The WebGPU engine is tried first and any failure (no adapter, missing
//   WebGPU, or a render-time exception such as the iOS Safari setViewport
//   crash) makes main.js rebuild the scene on the WebGL engine — the demo
//   still runs anywhere three.js can run (WebGL1/2).
//
// WebGPU path design notes:
// - Single forward pass: opaque, one draw call per mesh.
// - One global uniform buffer (view/proj/camera/time/8 lights).
// - One per-mesh uniform buffer (model + color + emissive), re-written per frame.
// - No shadow maps, bloom, LOD or post-processing (honest limits).

import * as THREE from 'three';
import { VERT, FRAG } from './shaders.js';

const GLOBALS_BYTES = 416; // 104 floats, see shaders.js
const MESH_BYTES = 96; // 24 floats (model + color + emissive)

function pad32(n) { return (n * 4 + 15) & ~15; }

function makeCanvasTexture(canvas) {
    return { kind: 'canvas', canvas };
}

export class Engine {
    constructor(canvas) {
        this.canvas = canvas;
        this.device = null;
        this.context = null;
        this.pipeline = null;
        this.sampler = null;
        this.globalBuffer = null;
        this.globalBindGroup = null;
        this._whiteHolder = null;
        this._gpuTextures = new Map();
        this.objects = [];
        this.isWebGPU = true;
        this.msSampleCount = 1; // 1 = no MSAA (fallback)
        this.msColorTexture = null;
        this.msDepthTexture = null;
        this.msColorView = null;
        this.msDepthView = null;
        this._qualityScale = 1; // adaptive raster scale: 1 = full, clamped in setQuality()
    }

    async init() {
        if (!navigator.gpu) throw new Error('WebGPU is not available in this browser.');
        this.context = this.canvas.getContext('webgpu');
        if (!this.context) throw new Error('Could not get a WebGPU context.');

        const adapter = await navigator.gpu.requestAdapter({ powerPreference: 'high-performance' });
        if (!adapter) throw new Error('No WebGPU adapter available.');

        this.device = await adapter.requestDevice();
        this.device.lost.then((info) => { console.error('WebGPU device lost', info.reason); });

        this._createPipeline();
        this.sampler = this.device.createSampler({
            magFilter: 'linear',
            minFilter: 'linear',
            addressModeU: 'repeat',
            addressModeV: 'repeat',
        });
        this._createGlobals();
        this.configureSurface();
        this.resize();
        // Probe: actually render one frame. If WebGPU crashes on this browser
        // (e.g. WebKit/iOS Safari), bail out here so main.js can fall back to
        // the WebGL engine instead of showing a broken screen.
        this.render();
        return this;
    }

    setQuality(scale) {
        const next = Math.max(0.5, Math.min(1, scale));
        if (Math.abs(next - this._qualityScale) < 0.01) return;
        this._qualityScale = next;
        this.resize();
    }

    resize() {
        const dpr = Math.min(window.devicePixelRatio || 1, 2);
        const scale = this._qualityScale || 1;
        const width = Math.max(1, Math.floor(this.canvas.clientWidth * dpr * scale));
        const height = Math.max(1, Math.floor(this.canvas.clientHeight * dpr * scale));
        if (this.canvas.width !== width || this.canvas.height !== height) {
            this.canvas.width = width;
            this.canvas.height = height;
            this.configureSurface();
        }
    }

    configureSurface() {
        if (!this.context) return;
        const format = this.context.getPreferredCanvasFormat?.() || 'bgra8unorm';
        this.context.configure({ device: this.device, format, alphaMode: 'opaque' });
        this._format = format;
        this._createMsTargets();
    }

    _createMsTargets() {
        const w = this.canvas.width;
        const h = this.canvas.height;
        if (w < 1 || h < 1) return;

        const oldColor = this.msColorTexture;
        const oldDepthMs = this.msDepthTexture;
        const oldDepth = this.depthTexture;

        // plain depth (always, used by the non-MSAA path)
        this.depthTexture = this.device.createTexture({
            size: [w, h], format: 'depth24plus', usage: GPUTextureUsage.RENDER_ATTACHMENT,
        });
        this.depthView = this.depthTexture.createView();

        // MSAA color + depth (best effort 4x / 2x, plain otherwise)
        this.msSampleCount = 1;
        this.msColorTexture = null; this.msColorView = null;
        this.msDepthTexture = null; this.msDepthView = null;
        for (const cand of [4, 2]) {
            let ct = null, dt = null, colorOk = false, depthOk = false;
            try {
                ct = this.device.createTexture({
                    size: [w, h], format: this._format || 'bgra8unorm',
                    sampleCount: cand, usage: GPUTextureUsage.RENDER_ATTACHMENT_OPTIONALLY_SAMPLED,
                });
                colorOk = true;
            } catch (_) { /* unsupported */ }
            try {
                dt = this.device.createTexture({
                    size: [w, h], format: 'depth24plus',
                    sampleCount: cand, usage: GPUTextureUsage.RENDER_ATTACHMENT_OPTIONALLY_SAMPLED,
                });
                depthOk = true;
            } catch (_) { /* unsupported */ }
            if (colorOk && depthOk) {
                this.msSampleCount = cand;
                this.msColorTexture = ct;
                this.msColorView = ct.createView({ samples: cand });
                this.msDepthTexture = dt;
                this.msDepthView = dt.createView({ samples: cand });
                break;
            }
            if (colorOk) ct.destroy();
            if (depthOk) dt.destroy();
        }

        if (oldColor) oldColor.destroy();
        if (oldDepthMs) oldDepthMs.destroy();
        if (oldDepth) oldDepth.destroy();
    }

    _createPipeline() {
        const module = this.device.createShaderModule({ code: VERT });
        const fragmentModule = this.device.createShaderModule({ code: FRAG });
        const positionBufferLayout = {
            arrayStride: 12,
            attributes: [{ shaderLocation: 0, offset: 0, format: 'float32x3' }],
        };
        const normalBufferLayout = {
            arrayStride: 12,
            attributes: [{ shaderLocation: 1, offset: 0, format: 'float32x3' }],
        };
        const uvBufferLayout = {
            arrayStride: 8,
            attributes: [{ shaderLocation: 2, offset: 0, format: 'float32x2' }],
        };
        const layout = this.device.createPipelineLayout({
            bindGroupLayouts: [
                this.device.createBindGroupLayout({ entries: [{
                    binding: 0, visibility: GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT, buffer: { type: 'uniform' },
                }] }),
                this.device.createBindGroupLayout({ entries: [{
                    binding: 0, visibility: GPUShaderStage.VERTEX, buffer: { type: 'uniform' },
                }] }),
                this.device.createBindGroupLayout({ entries: [
                    { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
                    { binding: 1, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
                ] }),
            ],
        });
        this.pipeline = this.device.createRenderPipeline({
            layout,
            vertex: { module, entryPoint: 'vs_main', buffers: [positionBufferLayout, normalBufferLayout, uvBufferLayout] },
            fragment: { module: fragmentModule, entryPoint: 'fs_main', targets: [{ format: this._format || 'bgra8unorm' }] },
            primitive: { topology: 'triangle-list', cullMode: 'back' },
            depthStencil: { depthWriteEnabled: true, depthCompare: 'less', format: 'depth24plus' },
        });
    }

    _createGlobals() {
        this.globalBuffer = this.device.createBuffer({
            size: GLOBALS_BYTES, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
        });
        this.globalData = new Float32Array(GLOBALS_BYTES / 4);
        this.globalDataCount = new Uint32Array(this.globalData.buffer);
        this.globalBindGroup = this.device.createBindGroup({
            layout: this.pipeline.getBindGroupLayout(0),
            entries: [{ binding: 0, resource: { buffer: this.globalBuffer } }],
        });
    }

    _gpuTextureFor(holder) {
        if (!holder || holder.kind !== 'canvas' || !holder.canvas) return null;
        const cached = this._gpuTextures.get(holder);
        if (cached) return cached;
        const c = holder.canvas;
        const tex = this.device.createTexture({
            size: [c.width, c.height], format: 'rgba8unorm',
            usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
        });
        this.device.queue.copyExternalImageToTexture({ source: c }, { texture: tex }, [c.width, c.height]);
        this._gpuTextures.set(holder, tex);
        return tex;
    }

    // create a texture holder from a canvas element (used by both backends)
    createTexture(canvas) {
        return makeCanvasTexture(canvas);
    }

    whiteTexture() {
        if (this._whiteHolder) return this._whiteHolder;
        const c = document.createElement('canvas');
        c.width = 4; c.height = 4;
        const ctx = c.getContext('2d');
        ctx.fillStyle = '#ffffff';
        ctx.fillRect(0, 0, 4, 4);
        this._whiteHolder = makeCanvasTexture(c);
        return this._whiteHolder;
    }

    setGlobals({ view, proj, camera, time, lights, lightCount }) {
        const data = this.globalData;
        const count = Math.min(lights.length, 8);
        data.set(view, 0);
        data.set(proj, 16);
        data[32] = camera.x; data[33] = camera.y; data[34] = camera.z;
        data[35] = 1.0;
        data[36] = time;
        this.globalDataCount[37] = count;
        for (let i = 0; i < 8 * 8; i++) data[40 + i] = 0;
        for (let i = 0; i < count; i++) {
            const l = lights[i];
            const o = 40 + i * 8;
            data[o + 0] = l.pos.x; data[o + 1] = l.pos.y; data[o + 2] = l.pos.z;
            data[o + 3] = l.intensity;
            data[o + 4] = l.color.r; data[o + 5] = l.color.g; data[o + 6] = l.color.b;
            data[o + 7] = l.radius;
        }
        this.device.queue.writeBuffer(this.globalBuffer, 0, this.globalData);
    }

    _meshBindGroup1(mesh) {
        return this.device.createBindGroup({
            layout: this.pipeline.getBindGroupLayout(1),
            entries: [{ binding: 0, resource: { buffer: mesh.modelBuffer } }],
        });
    }

    _meshBindGroup2(mesh) {
        return this.device.createBindGroup({
            layout: this.pipeline.getBindGroupLayout(2),
            entries: [
                { binding: 0, resource: mesh.textureView },
                { binding: 1, resource: this.sampler },
            ],
        });
    }

    // geometry: { positions, normals, uvs, indices }
    addMesh(geo, { color = [1, 1, 1, 1], emissive = [0, 0, 0, 0], texture = null } = {}) {
        const { positions, normals, uvs, indices } = geo;
        const posCount = positions.length / 3;
        const normCount = normals.length / 3;
        const uvCount = uvs.length / 2;
        if (posCount !== normCount || posCount !== uvCount) throw new Error('Inconsistent mesh vertex counts');

        const posBuf = this.device.createBuffer({ size: positions.byteLength, usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST });
        const nrmBuf = this.device.createBuffer({ size: normals.byteLength, usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST });
        const uvBuf = this.device.createBuffer({ size: uvs.byteLength, usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST });
        const idxBuf = this.device.createBuffer({ size: indices.byteLength, usage: GPUBufferUsage.INDEX | GPUBufferUsage.COPY_DST });
        this.device.queue.writeBuffer(posBuf, 0, positions);
        this.device.queue.writeBuffer(nrmBuf, 0, normals);
        this.device.queue.writeBuffer(uvBuf, 0, uvs);
        this.device.queue.writeBuffer(idxBuf, 0, indices);

        // texture holder: explicit or white; view derived per mesh
        const finalHolder = texture || this.whiteTexture();
        const gpuTex = this._gpuTextureFor(finalHolder);
        const meshTexView = gpuTex ? gpuTex.createView() : null;

        const modelBuffer = this.device.createBuffer({ size: MESH_BYTES, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
        const modelData = new Float32Array(MESH_BYTES / 4);

        const obj = {
            visible: true,
            posBuf, nrmBuf, uvBuf, idxBuf,
            indexCount: indices.length,
            modelData,
            modelBuffer,
            color, emissive,
            textureView: meshTexView,
            model: new Float32Array([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]),
            // CPU side (needed to rebuild the scene on another backend):
            _geo: { positions, normals, uvs, indices },
            _texture: finalHolder,
        };

        obj.bindGroup1 = this._meshBindGroup1(obj);
        obj.bindGroup2 = this._meshBindGroup2(obj);
        this.objects.push(obj);
        return obj;
    }

    setMeshModel(mesh, model) {
        mesh.model = model;
        const data = mesh.modelData;
        data.set(model, 0);
        data[16] = mesh.color[0]; data[17] = mesh.color[1]; data[18] = mesh.color[2]; data[19] = mesh.color[3] ?? 1.0;
        data[20] = mesh.emissive[0]; data[21] = mesh.emissive[1]; data[22] = mesh.emissive[2]; data[23] = mesh.emissive[3] ?? 0.0;
        this.device.queue.writeBuffer(mesh.modelBuffer, 0, data);
    }

    setMeshEmissive(mesh, r, g, b, a = 1) {
        mesh.emissive = [r, g, b, a];
        this.setMeshModel(mesh, mesh.model);
    }

    render() {
        if (!this.context) return;
        const msWanted = this.msSampleCount > 1 && !!this.msColorView;
        const attempts = msWanted ? [{ ms: true }, { ms: false }] : [{ ms: false }];
        let lastErr = null;
        for (const { ms } of attempts) {
            const texture = this.context.getCurrentTexture();
            const textureView = texture.createView();
            const encoder = this.device.createCommandEncoder();
            const clearColor = { r: 0.012, g: 0.010, b: 0.009, a: 1.0 };
            const colorAttachment = ms
                ? { view: this.msColorView, resolveTarget: textureView, clearValue: clearColor, loadOp: 'clear', storeOp: 'store' }
                : { view: textureView, clearValue: clearColor, loadOp: 'clear', storeOp: 'store' };
            const depthView = ms ? this.msDepthView : this.depthView;
            try {
                // NOTE: no setViewport() call — the default viewport covers the
                // full render area, and calling it explicitly throws on WebKit/iOS Safari.
                const pass = encoder.beginRenderPass({
                    colorAttachments: [colorAttachment],
                    depthStencilAttachment: depthView ? {
                        view: depthView, depthLoadOp: 'clear', depthStoreOp: 'store',
                    } : undefined,
                });
                pass.setPipeline(this.pipeline);
                pass.setBindGroup(0, this.globalBindGroup);
                for (const obj of this.objects) {
                    if (!obj.visible) continue;
                    pass.setBindGroup(1, obj.bindGroup1);
                    pass.setBindGroup(2, obj.bindGroup2);
                    pass.setVertexBuffer(0, obj.posBuf);
                    pass.setVertexBuffer(1, obj.nrmBuf);
                    pass.setVertexBuffer(2, obj.uvBuf);
                    pass.setIndexBuffer(obj.idxBuf, 'uint32');
                    pass.drawIndexed(obj.indexCount);
                }
                pass.end();
                this.device.queue.submit([encoder.finish()]);
                return; // success
            } catch (err) {
                lastErr = err;
                console.error('render pass failed (ms =', ms, ')', err);
            }
        }
        if (lastErr) throw lastErr;
    }
}

// ---------- WebGL fallback engine ----------
// Used when WebGPU is unavailable or its renderer fails at runtime. Provides
// the same public API so the game scene can be rebuilt on it (see rebuildFrom).

export class WebGLEngine {
    constructor(canvas) {
        this.canvas = canvas;
        this.isWebGPU = false;
        this.objects = [];
        this._scene = null;
        this._camera = null;
        this._renderer = null;
        this._lights = [];
        this._ambient = null;
        this._textureCache = new Map();
        this._qualityScale = 1;
    }

    async init() {
        this._renderer = new THREE.WebGLRenderer({
            canvas: this.canvas,
            antialias: true,
            powerPreference: 'high-performance',
        });
        this._renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 2));
        this._renderer.setClearColor(0x030202, 1);
        // film-style tone mapping + correct color pipeline — the "cinematic" look
        this._renderer.outputColorSpace = THREE.SRGBColorSpace;
        this._renderer.toneMapping = THREE.ACESFilmicToneMapping;
        this._renderer.toneMappingExposure = 1.25;

        this._scene = new THREE.Scene();
        this._scene.fog = new THREE.Fog(0x040302, 5, 44);
        this._camera = new THREE.PerspectiveCamera(70, 1, 0.1, 120);
        this._camera.position.set(0, 1.65, -28);

        // world ambient: cool ceiling + warm floor + low intensity — never flat 0
        this._hemi = new THREE.HemisphereLight(0x39424f, 0x241f1a, 0.85);
        this._scene.add(this._hemi);
        this._ambient = new THREE.AmbientLight(0x2a2622, 0.35);
        this._scene.add(this._ambient);
        for (let i = 0; i < 8; i++) {
            const l = new THREE.PointLight(0xffffff, 0, 0, 0);
            l.visible = false;
            this._scene.add(l);
            this._lights.push(l);
        }

        this.resize();
        return this;
    }

    setQuality(scale) {
        const next = Math.max(0.5, Math.min(1, scale));
        if (Math.abs(next - this._qualityScale) < 0.01) return;
        this._qualityScale = next;
        this.resize();
    }

    resize() {
        if (!this._renderer) return;
        const dpr = Math.min(window.devicePixelRatio || 1, 2) * (this._qualityScale || 1);
        this._renderer.setPixelRatio(dpr);
        const w = Math.max(1, this.canvas.clientWidth);
        const h = Math.max(1, this.canvas.clientHeight);
        this._renderer.setSize(w, h, false);
    }

    createTexture(canvas) {
        return makeCanvasTexture(canvas);
    }

    whiteTexture() {
        return this.createTexture(this._whiteCanvas());
    }

    _whiteCanvas() {
        if (!this._whiteC) {
            const c = document.createElement('canvas');
            c.width = 4; c.height = 4;
            const ctx = c.getContext('2d');
            ctx.fillStyle = '#ffffff';
            ctx.fillRect(0, 0, 4, 4);
            this._whiteC = c;
        }
        return this._whiteC;
    }

    _threeTexture(holder) {
        if (!holder || holder.kind !== 'canvas' || !holder.canvas) return null;
        if (!holder._three) {
            const tex = new THREE.CanvasTexture(holder.canvas);
            tex.flipY = false;
            tex.wrapS = tex.wrapT = THREE.RepeatWrapping;
            tex.colorSpace = THREE.SRGBColorSpace;
            tex.needsUpdate = true;
            holder._three = tex;
        }
        return holder._three;
    }

    _buildMesh(obj) {
        const geo = obj._geo;
        if (!geo) throw new Error('mesh has no CPU geometry');
        const geometry = new THREE.BufferGeometry();
        geometry.setAttribute('position', new THREE.BufferAttribute(geo.positions, 3));
        if (geo.normals) geometry.setAttribute('normal', new THREE.BufferAttribute(geo.normals, 3));
        if (geo.uvs) geometry.setAttribute('uv', new THREE.BufferAttribute(geo.uvs, 2));
        if (geo.indices && geo.indices.length) geometry.setIndex(new THREE.BufferAttribute(geo.indices, 1));

        const map = obj._texture ? this._threeTexture(obj._texture) : null;
        const material = new THREE.MeshStandardMaterial({
            color: new THREE.Color(obj.color[0], obj.color[1], obj.color[2]),
            emissive: new THREE.Color(obj.emissive[0], obj.emissive[1], obj.emissive[2]),
            emissiveIntensity: 1.6,
            roughness: 0.82,
            metalness: 0.06,
            map,
            side: THREE.FrontSide,
            fog: true,
        });
        const mesh = new THREE.Mesh(geometry, material);
        mesh.matrixAutoUpdate = false;
        if (obj.model) {
            mesh.matrix.fromArray(obj.model);
            mesh.matrixWorldNeedsUpdate = true;
        }
        this._scene.add(mesh);
        obj.threeMesh = mesh;
        return obj;
    }

    addMesh(geo, { color = [1, 1, 1, 1], emissive = [0, 0, 0, 0], texture = null } = {}) {
        const holder = texture || this.whiteTexture();
        const obj = {
            visible: true,
            color, emissive,
            model: new Float32Array([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]),
            _geo: { positions: geo.positions, normals: geo.normals, uvs: geo.uvs, indices: geo.indices },
            _texture: holder,
            threeMesh: null,
        };
        this._buildMesh(obj);
        this.objects.push(obj);
        return obj;
    }

    // Rebuild meshes for objects created by another engine (shared scene state).
    rebuildFrom(objects) {
        this.objects = (objects || []).slice();
        for (const obj of this.objects) {
            if (obj.threeMesh) continue; // already rebuilt
            this._buildMesh(obj);
        }
        return this;
    }

    setMeshModel(mesh, model) {
        mesh.model = model;
        const m = mesh.threeMesh;
        if (m) {
            m.matrix.fromArray(model);
            m.matrixWorldNeedsUpdate = true;
        }
    }

    setMeshEmissive(mesh, r, g, b, a = 1) {
        mesh.emissive = [r, g, b, a];
        const m = mesh.threeMesh;
        if (m) {
            m.material.emissive.setRGB(r, g, b);
        }
    }

    _lightIntensity(l) {
        // approximate the shader's attenuation in three.js light units
        const i = l.intensity || 0;
        return Math.min(26, Math.max(0, i * 0.5));
    }

    setGlobals({ view, proj, camera, time, lights }) {
        // camera world matrix from view = matrixWorldInverse
        const world = new THREE.Matrix4().fromArray(view).invert();
        this._camera.matrixWorld.copy(world);
        this._camera.position.set(world.elements[12], world.elements[13], world.elements[14]);
        this._camera.quaternion.setFromRotationMatrix(world);
        this._camera.updateMatrixWorld();
        this._camera.projectionMatrix.fromArray(proj);
        this._camera.projectionMatrixInverse.copy(this._camera.projectionMatrix).invert();

        const pool = this._lights;
        for (let i = 0; i < pool.length; i++) {
            const light = pool[i];
            const l = lights[i];
            if (!l) { light.visible = false; continue; }
            light.visible = true;
            light.position.set(l.pos.x, l.pos.y, l.pos.z);
            light.color.setRGB(l.color.r, l.color.g, l.color.b);
            light.intensity = this._lightIntensity(l);
            light.distance = l.radius;
            light.decay = 0;
            light.visible = true;
        }
    }

    render() {
        if (!this._renderer) return;
        this._renderer.render(this._scene, this._camera);
    }
}

export { pad32 };
