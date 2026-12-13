import { readFileSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const root = join(dirname(fileURLToPath(import.meta.url)), '..');

function assert(cond, msg) {
    if (!cond) throw new Error('SMOKE TEST FAILED: ' + msg);
    console.log('ok  -', msg);
}

const required = [
    'game/index.html',
    'game/main.js',
    'game/engine.js',
    'game/shaders.js',
    'game/style.css',
    'game/vendor/three.module.js',
    'game/vendor/three.core.js',
];
for (const f of required) assert(existsSync(join(root, f)), `${f} exists`);

const html = readFileSync(join(root, 'game/index.html'), 'utf8');
assert(html.includes('./vendor/three.module.js'), 'import map references vendored three');
assert(html.includes('type="importmap"'), 'import map present');
assert(!/src="https?:\/\//.test(html), 'no external scripts');
assert(!/link rel="stylesheet" href="https?:\/\//.test(html), 'no external stylesheets');

const main = readFileSync(join(root, 'game/main.js'), 'utf8');
assert(main.includes('import { Engine'), 'main.js imports Engine');
assert(main.includes('navigator.gpu') || main.includes('WebGPU'), 'engine references WebGPU');

const engine = readFileSync(join(root, 'game/engine.js'), 'utf8');
assert(engine.includes('createRenderPipeline'), 'engine creates render pipeline');

const shaders = readFileSync(join(root, 'game/shaders.js'), 'utf8');
assert(shaders.includes('@vertex') && shaders.includes('@fragment'), 'shaders declare vertex and fragment functions');
assert(shaders.includes('struct Globals'), 'shaders define Globals uniform');

// WebGL fallback (must exist: engine runs anywhere via any three.js-capable browser)
const engine2 = engine;
for (const tok of ['WebGLEngine', 'rebuildFrom', 'createTexture', 'setGlobals', 'isWebGPU']) {
    assert(engine2.includes(tok), `engine includes ${tok}`);
}
assert(!/pass\.setViewport/.test(engine2), 'no explicit setViewport (throws on WebKit/iOS Safari)');
assert(engine2.includes('RENDER_ATTACHMENT_OPTIONALLY_SAMPLED'), 'MSAA render targets (best effort)');

console.log('\nSmoke tests passed.');
