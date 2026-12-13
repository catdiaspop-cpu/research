// Minimal WebGPU forward renderer used by the demo.
//
// Design notes:
// - Single forward path: opaque geometry, one mesh per draw call.
// - One global frame buffer (view/proj/camera/time/lights) shared by all meshes.
// - One per-mesh buffer (model + color + emissive), updated every frame.
// - Textures are opaque (no alpha blending), so there is no sorting pass.
// - Honest limits: no shadow maps, no bloom, no LOD, no post-processing.

import { VERT, FRAG } from './shaders.js';

const GLOBALS_BYTES = 416; // 104 floats, see shaders.js
const MESH_BYTES = 96; // 24 floats (model + color + emissive)

function pad32(n) { return (n * 4 + 15) & ~15; }

export class Engine {
    constructor(canvas) {
        this.canvas = canvas;
        this.device = null;
        this.context = null;
        this.pipeline = null;
        this.sampler = null;
        this.globalBuffer = null;
        this.globalBindGroup = null;
        this._whiteTexture = null;
        this.objects = []; // {mesh, model:Float32Array, buffer, bindGroup1}
        this.samplerIndex = 0;
        this.msSampleCount = 1; // 1 = no MSAA (fallback)
        this.msColorTexture = null;
        this.msDepthTexture = null;
        this.msColorView = null;
        this.msDepthView = null;
    }

    async init() {
        if (!navigator.gpu) {
            throw new Error('WebGPU is not available in this browser. Use Chrome, Edge, or Safari 26+.');
        }
        this.context = this.canvas.getContext('webgpu');
        if (!this.context) throw new Error('Could not get a WebGPU context.');

        const adapter = await navigator.gpu.requestAdapter({
            powerPreference: 'high-performance',
        });
        if (!adapter) throw new Error('No WebGPU adapter available.');

        this.device = await adapter.requestDevice();
        this.device.lost.then((info) => {
            console.error('WebGPU device lost', info.reason);
        });

        this.configureSurface();
        this._createPipeline();
        this.sampler = this.device.createSampler({
            magFilter: 'linear',
            minFilter: 'linear',
            addressModeU: 'repeat',
            addressModeV: 'repeat',
        });
        this._createGlobals();
        this.resize();
        return this;
    }

    resize() {
        const dpr = Math.min(window.devicePixelRatio || 1, 2);
        const width = Math.max(1, Math.floor(this.canvas.clientWidth * dpr));
        const height = Math.max(1, Math.floor(this.canvas.clientHeight * dpr));
        if (this.canvas.width !== width || this.canvas.height !== height) {
            this.canvas.width = width;
            this.canvas.height = height;
            this.configureSurface();
        }
    }

    configureSurface() {
        const format = this.context.getPreferredCanvasFormat?.() || 'bgra8unorm';
        this.context.configure({
            device: this.device,
            format,
            alphaMode: 'opaque',
        });
        this._format = format;
        this._createMsTargets();
    }

    // Create (or re-create) render targets:
    // - plain single-sample depth view (always, used by the non-MSAA path)
    // - multisampled color + depth views (auto-resolved into the swapchain;
    //   best-effort, falls back to plain when MSAA is unsupported)
    _createMsTargets() {
        const w = this.canvas.width;
        const h = this.canvas.height;
        if (w < 1 || h < 1) return;

        const oldColor = this.msColorTexture;
        const oldDepthMs = this.msDepthTexture;
        const oldDepth = this.depthTexture;

        // plain depth (always)
        this.depthTexture = this.device.createTexture({
            size: [w, h],
            format: 'depth24plus',
            usage: GPUTextureUsage.RENDER_ATTACHMENT,
        });
        this.depthView = this.depthTexture.createView();

        // MSAA color + depth (best effort)
        this.msSampleCount = 1;
        this.msColorTexture = null;
        this.msColorView = null;
        this.msDepthTexture = null;
        this.msDepthView = null;
        for (const cand of [4, 2]) {
            let ct = null, dt = null, colorOk = false, depthOk = false;
            try {
                ct = this.device.createTexture({
                    size: [w, h],
                    format: this._format || 'bgra8unorm',
                    sampleCount: cand,
                    usage: GPUTextureUsage.RENDER_ATTACHMENT_OPTIONALLY_SAMPLED,
                });
                colorOk = true;
            } catch (_) { /* unsupported */ }
            try {
                dt = this.device.createTexture({
                    size: [w, h],
                    format: 'depth24plus',
                    sampleCount: cand,
                    usage: GPUTextureUsage.RENDER_ATTACHMENT_OPTIONALLY_SAMPLED,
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

        // vertex layouts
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
                this.device.createBindGroupLayout({
                    entries: [{
                        binding: 0,
                        visibility: GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT,
                        buffer: { type: 'uniform' },
                    }],
                }),
                this.device.createBindGroupLayout({
                    entries: [{
                        binding: 0,
                        visibility: GPUShaderStage.VERTEX,
                        buffer: { type: 'uniform' },
                    }],
                }),
                this.device.createBindGroupLayout({
                    entries: [
                        { binding: 0, visibility: GPUShaderStage.FRAGMENT, texture: { sampleType: 'float' } },
                        { binding: 1, visibility: GPUShaderStage.FRAGMENT, sampler: { type: 'filtering' } },
                    ],
                }),
            ],
        });

        this.pipeline = this.device.createRenderPipeline({
            layout,
            vertex: {
                module,
                entryPoint: 'vs_main',
                buffers: [
                    positionBufferLayout,
                    normalBufferLayout,
                    uvBufferLayout,
                ],
            },
            fragment: {
                module: fragmentModule,
                entryPoint: 'fs_main',
                targets: [{ format: this._format || 'bgra8unorm' }],
            },
            primitive: { topology: 'triangle-list', cullMode: 'back' },
            depthStencil: {
                depthWriteEnabled: true,
                depthCompare: 'less',
                format: 'depth24plus',
            },
        });
    }

    _createGlobals() {
        this.globalBuffer = this.device.createBuffer({
            size: GLOBALS_BYTES,
            usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
        });
        // pad to 416 bytes; keep the array beyond HF efficient
        this.globalData = new Float32Array(GLOBALS_BYTES / 4);
        this.globalDataCount = new Uint32Array(this.globalData.buffer);
        this.globalBindGroup = this.device.createBindGroup({
            layout: this.pipeline.getBindGroupLayout(0),
            entries: [{ binding: 0, resource: { buffer: this.globalBuffer } }],
        });
    }

    whiteTexture() {
        if (this._whiteTexture) return this._whiteTexture;
        const c = document.createElement('canvas');
        c.width = 4; c.height = 4;
        const ctx = c.getContext('2d');
        ctx.fillStyle = '#ffffff';
        ctx.fillRect(0, 0, 4, 4);
        this._whiteTexture = this.createTexture(c);
        return this._whiteTexture;
    }

    // create a GPU texture from a canvas element
    createTexture(canvas) {
        const tex = this.device.createTexture({
            size: [canvas.width, canvas.height],
            format: 'rgba8unorm',
            usage: GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST,
        });
        this.device.queue.copyExternalImageToTexture(
            { source: canvas },
            { texture: tex },
            [canvas.width, canvas.height]
        );
        return tex;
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
        // clear lights
        for (let i = 0; i < 8 * 8; i++) data[40 + i] = 0;
        for (let i = 0; i < count; i++) {
            const l = lights[i];
            const o = 40 + i * 8;
            data[o + 0] = l.pos.x;
            data[o + 1] = l.pos.y;
            data[o + 2] = l.pos.z;
            data[o + 3] = l.intensity;
            data[o + 4] = l.color.r;
            data[o + 5] = l.color.g;
            data[o + 6] = l.color.b;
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
                { binding: 0, resource: mesh.texture.view },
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
        if (posCount !== normCount || posCount !== uvCount) {
            throw new Error('Inconsistent mesh vertex counts');
        }

        const posBuf = this.device.createBuffer({
            size: positions.byteLength,
            usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST,
        });
        const nrmBuf = this.device.createBuffer({
            size: normals.byteLength,
            usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST,
        });
        const uvBuf = this.device.createBuffer({
            size: uvs.byteLength,
            usage: GPUBufferUsage.VERTEX | GPUBufferUsage.COPY_DST,
        });
        const idxBuf = this.device.createBuffer({
            size: indices.byteLength,
            usage: GPUBufferUsage.INDEX | GPUBufferUsage.COPY_DST,
        });

        this.device.queue.writeBuffer(posBuf, 0, positions);
        this.device.queue.writeBuffer(nrmBuf, 0, normals);
        this.device.queue.writeBuffer(uvBuf, 0, uvs);
        this.device.queue.writeBuffer(idxBuf, 0, indices);

        const finalTexture = texture || this.whiteTexture();
        const meshTexView = finalTexture.createView();

        const modelBuffer = this.device.createBuffer({
            size: MESH_BYTES,
            usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST,
        });
        const modelData = new Float32Array(MESH_BYTES / 4); // 0-15: model, 16-19: color, 20-23: emissive

        const obj = {
            visible: true,
            posBuf, nrmBuf, uvBuf, idxBuf,
            indexCount: indices.length,
            modelData,
            modelBuffer,
            color, emissive,
            texture: { view: meshTexView },
            model: new Float32Array([
                1, 0, 0, 0,
                0, 1, 0, 0,
                0, 0, 1, 0,
                0, 0, 0, 1,
            ]),
        };

        obj.bindGroup1 = this._meshBindGroup1(obj);
        obj.bindGroup2 = this._meshBindGroup2(obj);
        this.objects.push(obj);
        return obj;
    }

    setMeshModel(mesh, model) {
        mesh.model = model;
        const data = mesh.modelData;
        // write model
        data.set(model, 0);
        data[16] = mesh.color[0];
        data[17] = mesh.color[1];
        data[18] = mesh.color[2];
        data[19] = mesh.color[3] ?? 1.0;
        data[20] = mesh.emissive[0];
        data[21] = mesh.emissive[1];
        data[22] = mesh.emissive[2];
        data[23] = mesh.emissive[3] ?? 0.0;
        this.device.queue.writeBuffer(mesh.modelBuffer, 0, data);
    }

    setMeshEmissive(mesh, r, g, b, a = 1) {
        mesh.emissive = [r, g, b, a];
        // re-write current model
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
                        view: depthView,
                        depthLoadOp: 'clear',
                        depthStoreOp: 'store',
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

export { pad32 };
