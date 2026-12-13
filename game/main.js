// ПАЛАТА 7 — WebGPU demo scene.
// A large abandoned hospital: overgrown, foggy, eerie. Four monster types
// wandering the halls. Fully local, no network resources.

import * as THREE from 'three';
import { Engine, WebGLEngine } from './engine.js';

const VERSION = 'v0.6.0';
const ID16 = new Float32Array([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]);

// ---------- procedural textures ----------

function makeCanvas(size) {
    const c = document.createElement('canvas');
    c.width = c.height = size;
    return c;
}

function tileFloor(ctx, size) {
    // dark concrete tiles with grime and stains
    ctx.fillStyle = '#1a1713';
    ctx.fillRect(0, 0, size, size);
    const tile = size / 8;
    for (let i = 0; i < 8; i++) {
        for (let j = 0; j < 8; j++) {
            const shade = 0.78 + Math.random() * 0.35;
            ctx.fillStyle = `rgb(${Math.floor(36 * shade)},${Math.floor(33 * shade)},${Math.floor(28 * shade)})`;
            ctx.fillRect(i * tile + 1, j * tile + 1, tile - 2, tile - 2);
        }
    }
    // grime streaks
    for (let g = 0; g < 30; g++) {
        const x = Math.random() * size;
        const y = Math.random() * size;
        const r = 10 + Math.random() * 60;
        const grad = ctx.createRadialGradient(x, y, 0, x, y, r);
        grad.addColorStop(0, 'rgba(0,0,0,0.55)');
        grad.addColorStop(1, 'rgba(0,0,0,0)');
        ctx.fillStyle = grad;
        ctx.fillRect(x - r, y - r, r * 2, r * 2);
    }
    // dirty lines
    ctx.strokeStyle = 'rgba(0,0,0,0.5)';
    for (let g = 0; g < 6; g++) {
        ctx.beginPath();
        let x = Math.random() * size;
        let y = 0;
        ctx.moveTo(x, y);
        while (y < size) {
            y += 20 + Math.random() * 40;
            x += (Math.random() - 0.5) * 30;
            ctx.lineTo(x, y);
        }
        ctx.lineWidth = 2 + Math.random() * 4;
        ctx.stroke();
    }
    // cracks: sharp, thin, branching
    for (let g = 0; g < 8; g++) {
        ctx.strokeStyle = 'rgba(0,0,0,0.6)';
        ctx.lineWidth = 1;
        ctx.beginPath();
        let x = Math.random() * size;
        let y = Math.random() * size;
        ctx.moveTo(x, y);
        for (let j = 0; j < 5; j++) {
            x += (Math.random() - 0.5) * 40;
            y += Math.random() * 30;
            ctx.lineTo(x, y);
        }
        ctx.stroke();
    }
    // scattered grime stains (dark wet puddles)
    for (let g = 0; g < 10; g++) {
        const x = Math.random() * size;
        const y = Math.random() * size;
        const r = 12 + Math.random() * 45;
        const grad = ctx.createRadialGradient(x, y, 0, x, y, r);
        grad.addColorStop(0, 'rgba(8,6,4,0.5)');
        grad.addColorStop(1, 'rgba(8,6,4,0)');
        ctx.fillStyle = grad;
        ctx.fillRect(x - r, y - r, r * 2, r * 2);
    }
}

function plasterWall(ctx, size) {
    ctx.fillStyle = '#5c574a';
    ctx.fillRect(0, 0, size, size);
    // aged plaster speckle
    for (let i = 0; i < 3000; i++) {
        const v = Math.random();
        ctx.fillStyle = `rgba(${v < 0.5 ? '0,0,0' : '255,250,240'},${(0.05 + Math.random() * 0.08).toFixed(3)})`;
        ctx.fillRect(Math.random() * size, Math.random() * size, 1 + Math.random() * 3, 1 + Math.random() * 3);
    }
    // water streaks
    for (let i = 0; i < 10; i++) {
        const x = Math.random() * size;
        const w = 6 + Math.random() * 30;
        const grd = ctx.createLinearGradient(x, 0, x, size);
        grd.addColorStop(0, 'rgba(20,14,10,0.0)');
        grd.addColorStop(1, 'rgba(20,14,10,0.55)');
        ctx.fillStyle = grd;
        ctx.fillRect(x, 0, w, size);
    }
    // dark bottom band
    const g = ctx.createLinearGradient(0, size * 0.6, 0, size);
    g.addColorStop(0, 'rgba(0,0,0,0)');
    g.addColorStop(1, 'rgba(8,5,4,0.85)');
    ctx.fillStyle = g;
    ctx.fillRect(0, 0, size, size);
    // peeling paint spots (bright under-layer peeking through)
    for (let g = 0; g < 6; g++) {
        const x = Math.random() * size;
        const y = Math.random() * size * 0.7;
        const r = 8 + Math.random() * 28;
        ctx.fillStyle = 'rgba(198,190,170,0.28)';
        ctx.beginPath();
        ctx.ellipse(x, y, r, r * 0.55, Math.random() * Math.PI, 0, Math.PI * 2);
        ctx.fill();
    }
    // grime spots lower half
    for (let g = 0; g < 14; g++) {
        const x = Math.random() * size;
        const y = size * 0.5 + Math.random() * size * 0.5;
        const r = 6 + Math.random() * 22;
        const grad = ctx.createRadialGradient(x, y, 0, x, y, r);
        grad.addColorStop(0, 'rgba(10,7,5,0.45)');
        grad.addColorStop(1, 'rgba(10,7,5,0)');
        ctx.fillStyle = grad;
        ctx.fillRect(x - r, y - r, r * 2, r * 2);
    }
}

function ceilingTexture(ctx, size) {
    ctx.fillStyle = '#26241f';
    ctx.fillRect(0, 0, size, size);
    const cell = size / 6;
    for (let i = 0; i < 6; i++) {
        for (let j = 0; j < 6; j++) {
            ctx.strokeStyle = 'rgba(0,0,0,0.45)';
            ctx.lineWidth = 3;
            ctx.strokeRect(i * cell + 2, j * cell + 2, cell - 4, cell - 4);
        }
    }
}

function brickTexture(ctx, size) {
    ctx.fillStyle = '#3a2620';
    ctx.fillRect(0, 0, size, size);
    const rows = 7, cols = 5;
    const rw = size / cols, rh = size / rows;
    for (let i = 0; i < rows; i++) {
        for (let j = 0; j < cols; j++) {
            const x = j * rw + (i % 2 ? rw / 2 : 0);
            const shade = 0.7 + Math.random() * 0.5;
            ctx.fillStyle = `rgb(${Math.floor(70 * shade)},${Math.floor(40 * shade)},${Math.floor(30 * shade)})`;
            ctx.fillRect(x + 2, i * rh + 2, rw - 4, rh - 4);
        }
    }
    ctx.fillStyle = 'rgba(0,0,0,0.25)';
    ctx.fillRect(0, size * 0.75, size, size * 0.25);
    // per-brick noise
    for (let i = 0; i < 400; i++) {
        const v = Math.random();
        ctx.fillStyle = `rgba(0,0,0,${(0.1 + Math.random() * 0.25).toFixed(3)})`;
        ctx.fillRect(Math.random() * size, Math.random() * size, 1 + Math.random() * 4, 1 + Math.random() * 4);
    }
    // water drip lines
    for (let g = 0; g < 8; g++) {
        const x = Math.random() * size;
        const w = 3 + Math.random() * 8;
        const grad = ctx.createLinearGradient(x, 0, x, size);
        grad.addColorStop(0, 'rgba(15,10,8,0)');
        grad.addColorStop(1, 'rgba(15,10,8,0.55)');
        ctx.fillStyle = grad;
        ctx.fillRect(x, 0, w, size);
    }
}

function posterTexture(ctx, size) {
    // faded patient chart posters
    ctx.fillStyle = '#d9d4c4';
    ctx.fillRect(0, 0, size, size);
    ctx.fillStyle = 'rgba(120,60,40,0.25)';
    ctx.fillRect(size * 0.08, size * 0.08, size * 0.84, size * 0.16);
    ctx.fillStyle = 'rgba(60,60,80,0.35)';
    ctx.fillRect(size * 0.1, size * 0.32, size * 0.8, size * 0.05);
    ctx.fillRect(size * 0.1, size * 0.42, size * 0.8, size * 0.05);
    ctx.fillRect(size * 0.1, size * 0.52, size * 0.6, size * 0.05);
    // red stamp
    ctx.strokeStyle = 'rgba(180,30,30,0.8)';
    ctx.lineWidth = 6;
    ctx.beginPath();
    ctx.arc(size * 0.78, size * 0.78, size * 0.16, 0, Math.PI * 2);
    ctx.stroke();
}

function corruptedEye(ctx, size) {
    ctx.fillStyle = '#0a0606';
    ctx.fillRect(0, 0, size, size);
    // grimy eye shape
    ctx.fillStyle = '#ffd9c0';
    ctx.beginPath();
    ctx.ellipse(size / 2, size / 2, size * 0.36, size * 0.24, 0, 0, Math.PI * 2);
    ctx.fill();
    ctx.fillStyle = '#1a0505';
    ctx.beginPath();
    ctx.ellipse(size / 2, size / 2, size * 0.13, size * 0.13, 0, 0, Math.PI * 2);
    ctx.fill();
}

// ---------- geometry helpers ----------

function extractGeo(g) {
    return {
        positions: new Float32Array(g.attributes.position.array),
        normals: new Float32Array(g.attributes.normal.array),
        uvs: new Float32Array(g.attributes.uv.array),
        indices: g.index ? new Uint32Array(g.index.array) : new Uint32Array(g.attributes.position.count),
    };
}

function box(w, h, d) { return new THREE.BoxGeometry(w, h, d); }
function plane(w, h) { return new THREE.PlaneGeometry(w, h); }
function cyl(rt, rb, h, seg = 14) { return new THREE.CylinderGeometry(rt, rb, h, seg); }
function sph(r, ws = 14, hs = 14) { return new THREE.SphereGeometry(r, ws, hs); }

// ---------- game state ----------

const START_HEALTH = 100;
const EYE_HEIGHT = 1.65;

const canvas = document.getElementById('game');
const overlay = document.getElementById('startOverlay');
const deathOverlay = document.getElementById('deathOverlay');
const startBtn = document.getElementById('startBtn');
const restartBtn = document.getElementById('restartBtn');
const hud = document.getElementById('hud');
const healthFill = document.getElementById('healthFill');
const healthText = document.getElementById('healthText');
const lightIcon = document.getElementById('lightIcon');
const hint = document.getElementById('hint');

let engine = null;
const player = {
    pos: new THREE.Vector3(0, EYE_HEIGHT, -28),
    yaw: Math.PI,
    pitch: 0,
    vel: new THREE.Vector3(),
    health: START_HEALTH,
    flashlight: true,
    invulnerableUntil: 0,
};

const keys = {};
let isPointerLocked = false;
let gameStarted = false;
let gameOver = false;
let time = 0;
let lastSpawnMonsters = 0;

const isTouch = window.matchMedia('(pointer: coarse)').matches || 'ontouchstart' in window || navigator.maxTouchPoints > 0;
if (isTouch) document.body.classList.add('is-touch');
const touchMove = { x: 0, y: 0 };
let touchSprint = false;

const lights = [];       // active point lights for shader
const flickerLights = []; // { light, phase, speed, min, max }
let currentLightCount = 0;

const monsters = [];

// ---------- camera helpers ----------

const camera = new THREE.PerspectiveCamera(70, 1, 0.1, 120);
const camTarget = new THREE.Vector3();

function forwardVector() {
    return new THREE.Vector3(
        Math.sin(player.yaw) * Math.cos(player.pitch),
        Math.sin(player.pitch),
        -Math.cos(player.yaw) * Math.cos(player.pitch)
    ).normalize();
}

function computeFrame() {
    const aspect = canvas.clientWidth / Math.max(1, canvas.clientHeight);
    camera.aspect = aspect;
    camera.fov = 70;
    camera.updateProjectionMatrix();

    const f = forwardVector();
    camera.position.copy(player.pos);
    camTarget.copy(player.pos).add(f);
    camera.lookAt(camTarget);
    camera.updateMatrixWorld();

    return {
        view: camera.matrixWorldInverse.elements,
        proj: camera.projectionMatrix.elements,
        camera: camera.position,
    };
}

// ---------- scene objects ----------

const sceneMeshes = [];

function addMesh(geo, opts) {
    const obj = engine.addMesh(extractGeo(geo), opts);
    obj.defaultModel = new Float32Array(16);
    obj.defaultModel.set([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1], 0);
    obj.visible = true;
    sceneMeshes.push(obj);
    return obj;
}

function makeMesh(geo, { x = 0, y = 0, z = 0, rx = 0, ry = 0, rz = 0, sx = 1, sy = 1, sz = 1, color = [1,1,1,1], emissive = [0,0,0,0], texture = null } = {}) {
    const mesh = addMesh(geo, { color, emissive, texture });
    const model = new THREE.Matrix4()
        .makeTranslation(x, y, z)
        .multiply(new THREE.Matrix4().makeRotationY(ry))
        .multiply(new THREE.Matrix4().makeRotationX(rx))
        .multiply(new THREE.Matrix4().makeRotationZ(rz))
        .multiply(new THREE.Matrix4().makeScale(sx, sy, sz));
    mesh.local = model;                    // local offset (relative to monster origin)
    mesh.model = model.elements;           // initial world transform
    return mesh;
}

function floatMesh(mesh, phase = 0, amp = 0.12) {
    // attach a gentle bobbing to a mesh: the mesh's transform re-set each frame
    mesh._bob = { phase, amp, baseY: mesh.model[13] };
}

function wallBox(x, z, w, d, h = 6, yExtra = 0) {
    return makeMesh(box(w, h, d), { x, y: h / 2 + yExtra, z, texture: texWall, color: [0.9, 0.85, 0.75, 1] });
}

// ---------- textures and materials built later ----------
let texFloor, texWall, texCeil, texBrick, texPoster;

function buildScene() {
    // ---- textures ----
    const floorCanvas = makeCanvas(512);
    tileFloor(floorCanvas.getContext('2d'), 512);
    texFloor = engine.createTexture(floorCanvas);

    const wallCanvas = makeCanvas(512);
    plasterWall(wallCanvas.getContext('2d'), 512);
    texWall = engine.createTexture(wallCanvas);

    const ceilCanvas = makeCanvas(256);
    ceilingTexture(ceilCanvas.getContext('2d'), 256);
    texCeil = engine.createTexture(ceilCanvas);

    const brickCanvas = makeCanvas(512);
    brickTexture(brickCanvas.getContext('2d'), 512);
    texBrick = engine.createTexture(brickCanvas);

    const posterCanvas = makeCanvas(256);
    posterTexture(posterCanvas.getContext('2d'), 256);
    texPoster = engine.createTexture(posterCanvas);

    // ---- floor & ceiling ----
    const floor = makeMesh(plane(80, 80), { x: 0, y: 0, z: 0, rx: -Math.PI / 2, color: [1,1,1,1], texture: texFloor });
    const ceiling = makeMesh(plane(80, 80), { x: 0, y: 6, z: 0, rx: Math.PI / 2, color: [1,1,1,1], texture: texCeil });

    // ---- perimeter walls (brick) ----
    wallBox(0, -40, 80, 2, 6);   // south (behind player)
    wallBox(0, 40, 80, 2, 6);   // north (far)
    wallBox(-40, 0, 2, 80, 6);  // west
    wallBox(40, 0, 2, 80, 6);   // east

    // ---- corridor + rooms along Z ----
    // entry hall (z from -40 to -20), corridor (z -20..15), room 7 (north)
    // side partitions
    wallBox(-12, -30, 2, 20);      // west divider, west-room
    wallBox(12, -30, 2, 20);       // east divider
    wallBox(-20, -30, 20, 2);      // west room back
    wallBox(20, -30, 20, 2);       // east room back
    wallBox(-20, -8, 2, 16);       // west corridor-to-hall
    wallBox(20, -8, 2, 16);        // east corridor-to-hall

    // room dividers along z
    wallBox(0, 12, 80, 2);         // main corridor to hall divider

    // room 7 at top
    wallBox(-16, 26, 2, 24);
    wallBox(16, 26, 2, 24);
    // room 7 doors (blocking north-south passage)
    const door7 = makeMesh(box(3, 4, 0.4), { x: 0, y: 2, z: 38, color: [0.35,0.05,0.05,1], emissive: [0.35,0.02,0.02,1] });
    // door frame emissive red
    makeMesh(box(3.6, 4.4, 0.5), { x: 0, y: 2, z: 40, color: [0.2,0.02,0.02,1], emissive: [0.35,0.04,0.04,1] });

    // corridor pillars (brick bases)
    for (let i = 0; i < 6; i++) {
        const z = -22 + i * 8;
        makeMesh(cyl(0.7, 0.9, 6, 10), { x: -8, y: 3, z, texture: texBrick, color: [0.8,0.75,0.7,1] });
        makeMesh(cyl(0.7, 0.9, 6, 10), { x: 8, y: 3, z, texture: texBrick, color: [0.8,0.75,0.7,1] });
    }

    // scattered furniture/rubble in halls
    const r_positions = [
        { x: -28, z: -28, w: 6, d: 2 },
        { x: 26, z: -30, w: 5, d: 3 },
        { x: 26, z: 0, w: 4, d: 2 },
    ];
    r_positions.forEach(({ x, z, w, d }) => {
        makeMesh(box(w, 1.2, d), { x, y: 0.6, z, color: [0.55, 0.4, 0.3, 1], texture: texPoster });
    });

    // posters on walls (fade)
    makeMesh(plane(3, 3), { x: -11.9, y: 2.6, z: -30, ry: Math.PI / 2, color: [1,1,1,1], texture: texPoster });
    makeMesh(plane(3, 3), { x: 11.9, y: 2.6, z: -30, ry: -Math.PI / 2, color: [1,1,1,1], texture: texPoster });

    // ceiling light fixtures (emissive, not actually lit)
    const fixturePositions = [
        { x: -8, z: -28 }, { x: 8, z: -28 },
        { x: 0, z: -8 }, { x: 0, z: 4 },
        { x: -20, z: -10 }, { x: 20, z: -10 },
    ];
    fixturePositions.forEach(({ x, z }) => {
        makeMesh(plane(1.6, 1.6), { x, y: 5.7, z, rx: Math.PI / 2, color: [1,1,1,1], emissive: [0.9, 0.95, 1.0, 1] });
    });

    // red door markings
    makeMesh(plane(3.2, 1.1), { x: 0, y: 3.1, z: 41.9, ry: Math.PI, color: [1,1,1,1], emissive: [0.8,0.1,0.1,1] });
}

// ---------- monsters ----------

function capsuleGeometry(radiusTop, height, segments = 12) {
    return new THREE.CapsuleGeometry(radiusTop, height, 8, segments);
}

function createMonsterPatient() {
    // "le patient" — slow, restrained
    const mat = { color: [0.55, 0.5, 0.45, 1], emissive: [0, 0, 0, 0] };
    const group = new THREE.Group();
    const body = makeMesh(capsuleGeometry(0.42, 1.1), { color: mat.color, emissive: mat.emissive });
    const head = makeMesh(sph(0.28), { y: 1.55, color: mat.color });
    const eyeL = makeMesh(sph(0.05), { x: -0.11, y: 1.55, z: 0.24, color: [0.4,0.4,0.4,1], emissive: [0.55, 0.1, 0.05, 1] });
    const eyeR = makeMesh(sph(0.05), { x: 0.11, y: 1.55, z: 0.24, color: [0.4,0.4,0.4,1], emissive: [0.55, 0.1, 0.05, 1] });
    return { name: 'patient', meshes: [body, head, eyeL, eyeR], pos: new THREE.Vector3(10, 0, -15), spawn: new THREE.Vector3(10, 0, -15), speed: 1.35, attackRadius: 1.1, damage: 18, behavior: 'slow' };
}

function createMonsterPsy() {
    // "психическая монстры-пациент" — fast, dumb, frightening
    const body = makeMesh(capsuleGeometry(0.35, 1.3), { color: [0.85, 0.3, 0.42, 1], emissive: [0.25, 0.05, 0.08, 1] });
    const head = makeMesh(sph(0.25), { y: 1.75, color: [0.85, 0.3, 0.42, 1], emissive: [0.2, 0.04, 0.05, 1] });
    const eyeL = makeMesh(sph(0.04), { x: -0.10, y: 1.78, z: 0.23, color: [0.4,0.4,0.4,1], emissive: [1.0, 0.2, 0.6, 1] });
    const eyeR = makeMesh(sph(0.04), { x: 0.10, y: 1.78, z: 0.23, color: [0.4,0.4,0.4,1], emissive: [1.0, 0.2, 0.6, 1] });
    return { name: 'psy', meshes: [body, head, eyeL, eyeR], pos: new THREE.Vector3(-14, 0, -18), spawn: new THREE.Vector3(-14, 0, -18), speed: 2.6, attackRadius: 1.05, damage: 14, behavior: 'frantic', _phase: 0 };
}

function createMonsterPlague() {
    // "чумной доктор" — slow, eerie
    const body = makeMesh(capsuleGeometry(0.45, 1.2), { color: [0.22, 0.18, 0.16, 1], emissive: [0.0, 0.0, 0.0, 1] });
    const hood = makeMesh(cyl(0.55, 0.45, 0.9, 10), { y: 1.9, color: [0.14, 0.11, 0.11, 1] });
    const head = makeMesh(sph(0.22), { y: 1.62, color: [0.5, 0.42, 0.35, 1], emissive: [0.3, 0.2, 0.1, 1] });
    const eyeL = makeMesh(sph(0.045), { x: -0.09, y: 1.68, z: 0.2, color: [0.2,0.2,0.2,1], emissive: [0.9, 0.4, 0.2, 1] });
    const eyeR = makeMesh(sph(0.045), { x: 0.09, y: 1.68, z: 0.2, color: [0.2,0.2,0.2,1], emissive: [0.9, 0.4, 0.2, 1] });
    return { name: 'plague', meshes: [body, hood, head, eyeL, eyeR], pos: new THREE.Vector3(6, 0, 24), spawn: new THREE.Vector3(6, 0, 24), speed: 1.05, attackRadius: 1.35, damage: 22, behavior: 'slow' };
}

function createMonsterGhost() {
    // "призрак" — floats, light flicker
    const drape = makeMesh(cyl(0.55, 0.7, 1.5, 14), { color: [0.6, 0.85, 0.9, 1], emissive: [0.25, 0.45, 0.5, 1] });
    const head = makeMesh(sph(0.32), { y: 1.2, color: [0.65, 0.9, 0.95, 1], emissive: [0.3, 0.5, 0.55, 1] });
    const eyeL = makeMesh(sph(0.05), { x: -0.12, y: 1.28, z: 0.26, color: [0.1,0.1,0.1,1], emissive: [0.8, 0.95, 1.0, 1] });
    const eyeR = makeMesh(sph(0.05), { x: 0.12, y: 1.28, z: 0.26, color: [0.1,0.1,0.1,1], emissive: [0.8, 0.95, 1.0, 1] });
    return { name: 'ghost', meshes: [drape, head, eyeL, eyeR], pos: new THREE.Vector3(-24, 0, 8), spawn: new THREE.Vector3(-24, 0, 8), speed: 2.1, attackRadius: 1.3, damage: 16, behavior: 'hover', floatPhase: Math.random() * 10, _phase: 0 };
}

function spawnMonsters() {
    if (monsters.length) return;
    monsters.push(createMonsterPatient());
    monsters.push(createMonsterPsy());
    monsters.push(createMonsterPlague());
    monsters.push(createMonsterGhost());
    lastSpawnMonsters = time;
}

// ---------- interaction ----------

window.addEventListener('keydown', (e) => {
    keys[e.code] = true;
    if (e.code === 'KeyF' && gameStarted && !gameOver) toggleFlashlight();
    if (e.code === 'KeyM') toggleMute();
    if (e.code === 'Enter' && !gameStarted) startGame();
});
window.addEventListener('keyup', (e) => { keys[e.code] = false; });

document.addEventListener('mousemove', (e) => {
    if (!isPointerLocked) return;
    player.yaw -= e.movementX * 0.0024;
    player.pitch -= e.movementY * 0.0024;
    player.pitch = Math.max(-1.1, Math.min(1.1, player.pitch));
});

document.addEventListener('pointerlockchange', () => {
    isPointerLocked = document.pointerLockElement === canvas;
    if (isTouch) hint.textContent = 'Joystick — движение · Drag — обзор · свет — 🔦';
    else hint.textContent = isPointerLocked ? '' : 'Нажми F для фонарика · M для звука';
});

function toggleFlashlight() {
    player.flashlight = !player.flashlight;
    lightIcon.style.opacity = player.flashlight ? '1' : '0.35';
}

// ---------- physics ----------

const walls = [
    // perimeter
    { x: 0, z: -40, hw: 40, hd: 1 },
    { x: 0, z: 40, hw: 40, hd: 1 },
    { x: -40, z: 0, hw: 1, hd: 40 },
    { x: 40, z: 0, hw: 1, hd: 40 },
    // dividers
    { x: -12, z: -28, hw: 1, hd: 10 },
    { x: 12, z: -28, hw: 1, hd: 10 },
    { x: -26, z: -30, hw: 9, hd: 1 },
    { x: 26, z: -30, hw: 9, hd: 1 },
    { x: -20, z: -10, hw: 1, hd: 8 },
    { x: 20, z: -10, hw: 1, hd: 8 },
    { x: 0, z: 14, hw: 40, hd: 1 },
    // room 7
    { x: -16, z: 26, hw: 1, hd: 12 },
    { x: 16, z: 26, hw: 1, hd: 12 },
];

function collide(pos, radius) {
    for (const w of walls) {
        const closestX = Math.max(w.x - w.hw, Math.min(pos.x, w.x + w.hw));
        const closestZ = Math.max(w.z - w.hd, Math.min(pos.z, w.z + w.hd));
        const dx = pos.x - closestX;
        const dz = pos.z - closestZ;
        const distSq = dx * dx + dz * dz;
        if (distSq < radius * radius && distSq > 0.0001) {
            const dist = Math.sqrt(distSq);
            const push = (radius - dist) / dist;
            pos.x += dx * push;
            pos.z += dz * push;
        } else if (distSq <= 0.0001) {
            // inside the box: push out along smallest axis
            const overlapX = Math.min(pos.x - (w.x - w.hw), (w.x + w.hw) - pos.x);
            const overlapZ = Math.min(pos.z - (w.z - w.hd), (w.z + w.hd) - pos.z);
            if (overlapX < overlapZ) {
                pos.x = (pos.x - w.x) > 0 ? w.x + w.hw + radius : w.x - w.hw - radius;
            } else {
                pos.z = (pos.z - w.z) > 0 ? w.z + w.hd + radius : w.z - w.hd - radius;
            }
        }
    }
    // clamp to floor
    pos.x = Math.max(-38.5, Math.min(38.5, pos.x));
    pos.z = Math.max(-38.5, Math.min(38.5, pos.z));
}

// ---------- game loop ----------

let prevTs = 0;
let qualityScale = 1;
let qualityAccum = 0;
let qualityFrames = 0;
let qualityTimer = 0;
let batteryLevel = 1;

// Battery Status API (kryx-style power governance): low battery / critical
// charge pulls the Quality ceiling down so the demo survives low-power mode.
if (navigator.getBattery) {
    navigator.getBattery().then((b) => {
        const update = () => { batteryLevel = b.level; };
        update();
        b.addEventListener('levelchange', update);
        b.addEventListener('chargingchange', update);
    }).catch(() => {});
}

function loop(ts) {
    requestAnimationFrame(loop);
    const dt = Math.min(0.05, (ts - prevTs) / 1000 || 0.016);
    prevTs = ts;
    time += dt;
    if (gameStarted && !gameOver) updateSafe(dt);
    updateFlicker(dt);

    // adaptive resolution: keep the raster at full scale when we have headroom,
    // drop to 0.5x when frames are slow (self-heals both fast and slow devices)
    if (engine && engine.setQuality) {
        qualityAccum += dt;
        qualityFrames++;
        qualityTimer += dt;
        if (qualityTimer >= 1.2) {
            const avg = qualityAccum / Math.max(1, qualityFrames);
            qualityAccum = 0; qualityFrames = 0; qualityTimer = 0;
            const batteryCap = batteryLevel < 0.2 ? 0.5 : batteryLevel < 0.4 ? 0.6 : 1.0;
            if (avg > 0.028 && qualityScale > 0.5) {
                qualityScale = Math.max(0.5, qualityScale - 0.2);
            } else if (avg < 0.017 && qualityScale < batteryCap) {
                qualityScale = Math.min(batteryCap, qualityScale + 0.15);
            }
            if (batteryLevel < 0.2 && qualityScale > 0.5) qualityScale = 0.5;
            engine.setQuality(qualityScale);
        }
    }

    draw();
}

function updateFlicker(dt) {
    for (const f of flickerLights) {
        f.phase += dt * f.speed;
        f.light.pointIntensity = f.min + (f.max - f.min) * (0.5 + 0.5 * Math.sin(f.phase * 23 + Math.sin(f.phase * 3.7)));
    }
}

function updateSafe(dt) {
    try { update(dt); } catch (err) { showFatalError(err); console.error('update()', err); }
}

function update(dt) {
    // movement
    const forward = forwardVector();
    const right = new THREE.Vector3().crossVectors(forward, new THREE.Vector3(0, 1, 0)).normalize();
    const desired = new THREE.Vector3();
    if (keys['KeyW']) desired.add(forward);
    if (keys['KeyS']) desired.sub(forward);
    if (keys['KeyA']) desired.sub(right);
    if (keys['KeyD']) desired.add(right);
    if (touchMove.x !== 0) desired.addScaledVector(right, touchMove.x);
    if (touchMove.y !== 0) desired.addScaledVector(forward, touchMove.y);
    if (desired.lengthSq() > 0) desired.normalize();
    const speed = (keys['ShiftLeft'] || keys['ShiftRight'] || touchSprint) ? 5.2 : 3.0;
    const targetVel = desired.multiplyScalar(speed);
    player.vel.lerp(targetVel, 1 - Math.exp(-dt * 9));
    player.pos.addScaledVector(player.vel, dt);
    collide(player.pos, 0.55);
    player.pos.y = EYE_HEIGHT;

    // monsters
    for (const m of monsters) {
        const toPlayer = new THREE.Vector3().subVectors(player.pos, m.pos);
        toPlayer.y = 0;
        const dist = toPlayer.length();

        let desiredSpeed = 0;
        let moveAxis = new THREE.Vector3();
        let anim = 0;

        if (dist < 14) {
            desiredSpeed = m.speed;
            moveAxis = toPlayer.normalize();
        } else {
            // idle: slow wander
            desiredSpeed = m.speed * 0.28;
            moveAxis = new THREE.Vector3(Math.sin(time * 0.3 + m.pos.z), 0, Math.cos(time * 0.23 + m.pos.x)).normalize();
        }

        if (m.behavior === 'frantic') {
            m._phase = (m._phase || 0) + dt;
            const cycle = m._phase % 1.9;
            if (cycle < 0.5) { desiredSpeed = m.speed * 2.1; }
            else if (cycle < 1.2) { desiredSpeed = 0; }
            else { desiredSpeed = m.speed * 0.7; }
        }

        if (m.behavior === 'hover') {
            m._phase = (m._phase || 0) + dt;
            m.pos.y = 0.9 + Math.sin(m._phase * 1.4) * 0.35;
        }

        m.pos.addScaledVector(moveAxis, desiredSpeed * dt);
        collide(m.pos, 0.45);

        // update meshes
        const base = new THREE.Matrix4().makeTranslation(m.pos.x, m.pos.y, m.pos.z);
        for (const ms of m.meshes) {
            const world = new THREE.Matrix4().multiplyMatrices(base, ms.local);
            ms.model = world.elements;
        }

        // damage
        if (dist < m.attackRadius && time > player.invulnerableUntil) {
            player.health = Math.max(0, player.health - m.damage);
            player.invulnerableUntil = time + 1.5;
            damageFlash();
            if (player.health <= 0) gameOver = true;
        }
    }

    healthFill.style.width = player.health + '%';
    healthText.textContent = Math.max(0, Math.round(player.health)) + '%';
}

function damageFlash() {
    document.body.classList.add('shake');
    setTimeout(() => document.body.classList.remove('shake'), 180);
    heartbeat();
}

// ---------- draw ----------

function showFatalError(err) {
    try {
        const el = document.createElement('div');
        el.id = 'fatalError';
        el.style.cssText = 'position:fixed;inset:0;z-index:999;background:#180a08cc;display:flex;align-items:center;justify-content:center;padding:24px;text-align:center;color:#ffd9d9;font:13px/1.5 monospace';
        const name = (err && err.name) || 'Error';
        const message = (err && err.message) || String(err);
        const summary = name + ': ' + message;
        const stack = (err && err.stack) || String(err);
        el.innerHTML = '<div><h2 style="color:#ff6b6b;letter-spacing:.2em">ОШИБКА RENDER</h2>'
            + '<div style="font-size:15px;font-weight:600;margin:10px 0 6px;color:#ff9d9d">' + escapeHtml(summary) + '</div>'
            + '<div style="font-size:10px;color:#caa;margin-bottom:8px">версия ' + VERSION + '</div>'
            + '<pre style="max-width:640px;white-space:pre-wrap;text-align:left;font-size:10px;max-height:50vh;overflow:auto">' + escapeHtml(stack) + '</pre></div>';
        if (!document.getElementById('fatalError')) document.body.appendChild(el);
    } catch (_) {}
}

function escapeHtml(s) {
    return String(s).replace(/[&<>"]/g, (c) => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]));
}

let fallbackInFlight = false;

async function draw() {
    if (!engine || fallbackInFlight) return;
    try {
        drawInner();
    } catch (err) {
        if (!engine.isWebGPU) {
            showFatalError(err);
            console.error('draw()', err);
            return;
        }
        // WebGPU init passed but rendering failed (e.g. WebKit/iOS Safari).
        // Rebuild the scene on the WebGL fallback instead of a black screen.
        fallbackInFlight = true;
        console.warn('WebGPU render failed — rebuilding scene on WebGL:', err);
        try {
            const oldObjects = engine.objects;
            const fb = new WebGLEngine(canvas);
            await fb.init();
            fb.rebuildFrom(oldObjects);
            for (const obj of fb.objects) fb.setMeshModel(obj, obj.model || ID16);
            engine = fb;
            setWebGLMode(true);
        } catch (fallbackErr) {
            showFatalError(fallbackErr);
            console.error('WebGL fallback also failed:', fallbackErr);
        } finally {
            fallbackInFlight = false;
        }
    }
}

function drawInner() {
    const { view, proj, camera: camPos } = computeFrame();

    const lightList = [];
    // flashlight
    if (player.flashlight) {
        const f = forwardVector();
        lightList.push({
            pos: { x: player.pos.x + f.x * 0.8, y: player.pos.y + f.y * 0.8, z: player.pos.z + f.z * 0.8 },
            color: { r: 1.0, g: 0.82, b: 0.55 },
            intensity: 22,
            radius: 22,
        });
    }
    // static flicker lights
    flickerLights.forEach(f => lightList.push({
        pos: { x: f.lightX, y: f.lightY, z: f.lightZ },
        color: f.lightColor,
        intensity: f.light.pointIntensity * 0.8,
        radius: f.lightRadius,
    }));

    currentLightCount = lightList.length;
    engine.setGlobals({
        view, proj,
        camera: camPos,
        time,
        lights: lightList,
        lightCount: lightList.length,
    });

    const id = ID16;
    for (const obj of engine.objects) {
        if (!obj.visible) continue;
        engine.setMeshModel(obj, obj.model || id);
    }

    engine.render();

    if (gameOver) {
        overlay.style.display = 'none';
        deathOverlay.classList.add('show');
    }
}

// ---------- engine wiring ----------

let webGLMode = false;

function setWebGLMode(on) {
    if (on === webGLMode) return;
    webGLMode = on;
    document.querySelectorAll('.webglTag').forEach((el) => el.remove());
    if (!on) return;
    const tag = document.createElement('span');
    tag.className = 'webglTag';
    tag.style.cssText = 'padding:3px 10px;margin-left:8px;border-radius:4px;background:#3b2f14;color:#e8c96a;font-size:10px;letter-spacing:.2em;text-transform:uppercase';
    tag.textContent = 'WebGL режим';
    const startLine = document.querySelector('.versionLine');
    if (startLine) startLine.appendChild(tag);
    const badge = document.getElementById('versionBadge');
    if (badge) {
        const tag2 = document.createElement('span');
        tag2.className = 'webglTag';
        tag2.style.cssText = 'color:#e8c96a;margin-left:6px';
        tag2.textContent = '· WebGL';
        badge.appendChild(tag2);
    }
}

// WebGPU is flaky on iOS/Android WebKit and WebView — default to WebGL
// there (the proven kryx-style approach); WebGPU is the flagship path on
// desktop browsers that support it. The probe render in Engine.init() bails
// out to WebGL on ANY failure, so this is just the initial ordering.
function preferWebGL() {
    return isTouch;
}

async function bootstrap() {
    if (!preferWebGL()) {
        try {
            engine = await new Engine(canvas).init();
        } catch (err) {
            console.warn('WebGPU unavailable — falling back to WebGL:', err);
        }
    }
    if (!engine) {
        try {
            engine = await new WebGLEngine(canvas).init();
            setWebGLMode(true);
        } catch (fallbackErr) {
            showFatalError(fallbackErr);
            document.getElementById('errorOverlay').style.display = 'block';
            document.getElementById('errorText').textContent = fallbackErr.message || String(fallbackErr);
            console.error('Failed to start engine:', fallbackErr);
            return;
        }
    }
    buildScene();
    spawnMonsters();
    setupTouchControls();
    resize();
    window.addEventListener('resize', resize);
    wireFlickerLights();
    requestAnimationFrame(loop);
}

function resize() {
    if (!engine) return;
    engine.resize();
}

function wireFlickerLights() {
    // emergency red lights + a green lab light
    function addFlickerLight(x, y, z, color, speed, min, max, radius) {
        const fake = { pointIntensity: max };
        const cfg = { light: fake, phase: Math.random() * 10, speed, min, max, lightX: x, lightY: y, lightZ: z, lightColor: color, lightRadius: radius };
        flickerLights.push(cfg);
        return cfg;
    }
    addFlickerLight(-12, 4.5, -28, { r: 1.0, g: 0.12, b: 0.08 }, 1.3, 8, 18, 14);
    addFlickerLight(12, 4.5, -8, { r: 1.0, g: 0.12, b: 0.08 }, 0.9, 5, 14, 12);
    addFlickerLight(-24, 3.8, -6, { r: 0.25, g: 0.7, b: 0.4 }, 0.6, 5, 9, 10);
    addFlickerLight(0, 5.5, 26, { r: 0.85, g: 0.05, b: 0.05 }, 2.0, 10, 20, 16);
}


// ---------- touch controls ----------

const joy = document.getElementById('joystick');
const knob = document.getElementById('joystickKnob');
const btnTorch = document.getElementById('btnTorch');
const btnSprint = document.getElementById('btnSprint');

const joyCfg = { active: false, id: null, max: 52, baseX: 0, baseY: 0 };
const lookCfg = { active: false, id: null, lastX: 0, lastY: 0 };

function setupTouchControls() {
    if (!isTouch) return;
    if (!joy || !knob) return;

    joy.addEventListener('pointerdown', (e) => {
        e.preventDefault();
        joyCfg.active = true;
        joyCfg.id = e.pointerId;
        try { joy.setPointerCapture(e.pointerId); } catch (_) {}
        updateJoystick(e);
    });
    joy.addEventListener('pointermove', (e) => {
        if (!joyCfg.active || e.pointerId !== joyCfg.id) return;
        updateJoystick(e);
    });
    const endJoy = (e) => {
        if (e.pointerId !== joyCfg.id) return;
        joyCfg.active = false;
        joyCfg.id = null;
        touchMove.x = 0; touchMove.y = 0;
        knob.style.transform = 'translate(0,0)';
    };
    joy.addEventListener('pointerup', endJoy);
    joy.addEventListener('pointercancel', endJoy);

    function updateJoystick(e) {
        const rect = joy.getBoundingClientRect();
        const cx = rect.left + rect.width / 2;
        const cy = rect.top + rect.height / 2;
        const dx = e.clientX - cx;
        const dy = e.clientY - cy;
        const dist = Math.hypot(dx, dy);
        const clamp = Math.min(dist, joyCfg.max);
        const nx = dx / (dist || 1);
        const ny = dy / (dist || 1);
        knob.style.transform = `translate(${nx * clamp}px, ${ny * clamp}px)`;
        touchMove.x = nx * Math.min(1, dist / joyCfg.max);
        touchMove.y = -ny * Math.min(1, dist / joyCfg.max);
    }

    // look: drag on canvas (right 60% of screen)
    canvas.addEventListener('pointerdown', (e) => {
        if (!isTouch) return;
        if (e.pointerType === 'mouse') return;
        lookCfg.active = true;
        lookCfg.id = e.pointerId;
        lookCfg.lastX = e.clientX;
        lookCfg.lastY = e.clientY;
        try { canvas.setPointerCapture(e.pointerId); } catch (_) {}
    });
    canvas.addEventListener('pointermove', (e) => {
        if (!lookCfg.active || e.pointerId !== lookCfg.id) return;
        const dx = e.clientX - lookCfg.lastX;
        const dy = e.clientY - lookCfg.lastY;
        lookCfg.lastX = e.clientX;
        lookCfg.lastY = e.clientY;
        player.yaw -= dx * 0.0055;
        player.pitch -= dy * 0.0055;
        player.pitch = Math.max(-1.05, Math.min(1.05, player.pitch));
    });
    const endLook = (e) => {
        if (e.pointerId !== lookCfg.id) return;
        lookCfg.active = false;
        lookCfg.id = null;
    };
    canvas.addEventListener('pointerup', endLook);
    canvas.addEventListener('pointercancel', endLook);

    if (btnTorch) {
        btnTorch.addEventListener('click', (e) => {
            e.preventDefault();
            toggleFlashlight();
            btnTorch.classList.toggle('on', player.flashlight);
        });
    }
    if (btnSprint) {
        btnSprint.addEventListener('click', (e) => {
            e.preventDefault();
            touchSprint = !touchSprint;
            btnSprint.classList.toggle('active', touchSprint);
        });
    }
}

// ---------- start/restart ----------

startBtn.addEventListener('click', startGame);
restartBtn.addEventListener('click', restartGame);

function startGame() {
    if (!engine) return;
    gameStarted = true;
    gameOver = false;
    overlay.style.display = 'none';
    hud.classList.remove('hidden');
    deathOverlay.classList.remove('show');
    if (isTouch) hint.textContent = '';
    else hint.textContent = '';
    if (!isTouch) canvas.requestPointerLock?.();
}

function resetMonsters() {
    for (const m of monsters) {
        m.pos.copy(m.spawn);
        m.pos.y = 0;
        m._phase = 0;
    }
}

function restartGame() {
    player.pos.set(0, EYE_HEIGHT, -28);
    player.health = START_HEALTH;
    player.vel.set(0, 0, 0);
    player.yaw = Math.PI; player.pitch = 0;
    player.invulnerableUntil = 0;
    gameOver = false;
    gameStarted = true;
    resetMonsters();
    deathOverlay.classList.remove('show');
    if (!isTouch) canvas.requestPointerLock?.();
}

// ---------- audio ----------

let audioCtx = null, masterGain = null, muted = false;
const AudioEngine = {
    start() {
        if (audioCtx) return;
        try {
            audioCtx = new (window.AudioContext || window.webkitAudioContext)();
            masterGain = audioCtx.createGain();
            masterGain.gain.value = 0.35;
            masterGain.connect(audioCtx.destination);
            this.startDrone();
        } catch (e) { console.warn('Audio unavailable:', e); }
    },
    startDrone() {
        const ctx = audioCtx;
        const osc1 = ctx.createOscillator(); osc1.frequency.value = 54;
        const osc2 = ctx.createOscillator(); osc2.frequency.value = 54.6;
        const filter = ctx.createBiquadFilter(); filter.type = 'lowpass'; filter.frequency.value = 160;
        const gain = ctx.createGain(); gain.gain.value = 0.5;
        osc1.connect(filter); osc2.connect(filter); filter.connect(gain); gain.connect(masterGain);
        osc1.start(); osc2.start();
    },
    heartbeat() {
        if (!audioCtx) return;
        const ctx = audioCtx;
        const t = ctx.currentTime;
        [0, 0.32].forEach((off, i) => {
            const osc = ctx.createOscillator(); osc.frequency.value = 46;
            const g = ctx.createGain(); g.gain.setValueAtTime(0.0001, t + off);
            g.gain.exponentialRampToValueAtTime(0.55 - i * 0.2, t + off + 0.02);
            g.gain.exponentialRampToValueAtTime(0.0001, t + off + 0.28);
            osc.connect(g); g.connect(masterGain);
            osc.start(t + off); osc.stop(t + off + 0.3);
        });
    },
};

function heartbeat() { AudioEngine.heartbeat(); }

function toggleMute() {
    muted = !muted;
    if (masterGain) masterGain.gain.value = muted ? 0 : 0.35;
}

// hook start button to audio
startBtn.addEventListener('click', () => AudioEngine.start());

const versionText = document.getElementById('versionText');
if (versionText) versionText.textContent = VERSION;
const startVersionText = document.getElementById('startVersionText');
if (startVersionText) startVersionText.textContent = VERSION;

bootstrap();

// convenience for debug
window._game = { player, monsters, engine, spawnMonsters, restartGame };

window.addEventListener('error', (e) => {
    showFatalError(new Error(e.message + '\n' + (e.filename || '') + ':' + (e.lineno || '')));
});
