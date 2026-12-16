import assert from 'node:assert/strict';
import test from 'node:test';

import worker, { __test } from './worker.js';

const authEnvironment = {
  LIFEATLAS_LOGIN_USERNAME: 'lifeatlas-user',
  LIFEATLAS_LOGIN_PASSWORD: 'test-password-12345',
  LIFEATLAS_AUTH_SIGNING_KEY: 'test-signing-key-with-at-least-32-characters',
};

test('skincare keeps upstream gateway diagnostics without recording the body', async (t) => {
  const env = { ...authEnvironment, ARK_API_KEY: 'test-ark-secret' };
  const { accessToken } = await __test.issueTokenPair({
    username: env.LIFEATLAS_LOGIN_USERNAME,
    password: env.LIFEATLAS_LOGIN_PASSWORD,
    signingKey: env.LIFEATLAS_AUTH_SIGNING_KEY,
  });
  t.mock.method(console, 'info', () => {});
  const errors = t.mock.method(console, 'error', () => {});
  let correlationId;
  t.mock.method(globalThis, 'fetch', async (_url, init) => {
    correlationId = new Headers(init.headers).get('x-client-request-id');
    return new Response('<html>private upstream body</html>', {
      status: 520,
      headers: { 'Content-Type': 'text/html', 'CF-Ray': '0123456789abcdef-SIN' },
    });
  });
  const response = await worker.fetch(new Request('https://example.test/v1/skincare/plan', {
    method: 'POST',
    headers: { Authorization: `Bearer ${accessToken}` },
    body: JSON.stringify({
      profile: { goals: ['保湿补水'] },
      products: [{ id: 'cream', name: '测试面霜', category: '面霜' }],
    }),
  }), env);
  assert.equal(response.status, 502);
  assert.equal(errors.mock.callCount(), 1);
  assert.equal((await response.json()).code, 'ARK_GATEWAY');
  const [message] = errors.mock.calls[0].arguments;
  const event = JSON.parse(message);
  assert.match(correlationId, /^[0-9a-f-]{36}$/);
  assert.equal(event.clientRequestId, correlationId);
  assert.equal(event.phase, 'upstream_http');
  assert.equal(event.upstreamStatus, 520);
  assert.equal(event.upstreamFormat, 'html');
  assert.equal(event.upstreamRayId, '0123456789abcdef-SIN');
  assert.doesNotMatch(message, /private upstream body|test-ark-secret/);
});

test('health check reports configured model names without secrets', async () => {
  const response = await worker.fetch(
    new Request('https://example.test/health'),
    {},
  );
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.status, 'ok');
  assert.equal(body.models.image, 'doubao-seed-2-1-pro-260628');
  assert.equal(body.models.text, 'doubao-seed-2-1-turbo-260628');
});

test('login issues signed access and refresh tokens', async () => {
  const response = await worker.fetch(
    new Request('https://example.test/v1/auth/login', {
      method: 'POST',
      body: JSON.stringify({
        username: 'lifeatlas-user',
        password: 'test-password-12345',
      }),
    }),
    authEnvironment,
  );
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.username, 'lifeatlas-user');
  assert.equal(body.tokenType, 'Bearer');
  assert.equal(
    (await __test.verifyToken(body.accessToken, 'access', {
      username: authEnvironment.LIFEATLAS_LOGIN_USERNAME,
      password: authEnvironment.LIFEATLAS_LOGIN_PASSWORD,
      signingKey: authEnvironment.LIFEATLAS_AUTH_SIGNING_KEY,
    })).typ,
    'access',
  );
  assert.equal(
    (await __test.verifyToken(body.refreshToken, 'refresh', {
      username: authEnvironment.LIFEATLAS_LOGIN_USERNAME,
      password: authEnvironment.LIFEATLAS_LOGIN_PASSWORD,
      signingKey: authEnvironment.LIFEATLAS_AUTH_SIGNING_KEY,
    })).typ,
    'refresh',
  );
});

test('login uses one generic error for invalid credentials', async () => {
  const response = await worker.fetch(
    new Request('https://example.test/v1/auth/login', {
      method: 'POST',
      body: JSON.stringify({ username: 'unknown', password: 'wrong-password' }),
    }),
    authEnvironment,
  );
  assert.equal(response.status, 401);
  assert.deepEqual(await response.json(), { message: '账号或密码错误' });
});

test('login reports the invalid runtime variable without exposing its value', async () => {
  const response = await worker.fetch(
    new Request('https://example.test/v1/auth/login', {
      method: 'POST',
      body: JSON.stringify({ username: 'user', password: 'password' }),
    }),
    {
      LIFEATLAS_LOGIN_USERNAME: 'user',
      LIFEATLAS_LOGIN_PASSWORD: '123456789012',
      LIFEATLAS_AUTH_SIGNING_KEY: 'too-short',
    },
  );
  assert.equal(response.status, 503);
  assert.deepEqual(await response.json(), {
    message: 'AI 账号安全配置无效：LIFEATLAS_AUTH_SIGNING_KEY 需至少 32 位',
  });
});

test('refresh token returns a new token pair', async () => {
  const config = {
    username: authEnvironment.LIFEATLAS_LOGIN_USERNAME,
    password: authEnvironment.LIFEATLAS_LOGIN_PASSWORD,
    signingKey: authEnvironment.LIFEATLAS_AUTH_SIGNING_KEY,
  };
  const tokens = await __test.issueTokenPair(config);
  const response = await worker.fetch(
    new Request('https://example.test/v1/auth/refresh', {
      method: 'POST',
      body: JSON.stringify({ refreshToken: tokens.refreshToken }),
    }),
    authEnvironment,
  );
  assert.equal(response.status, 200);
  const refreshed = await response.json();
  assert.notEqual(refreshed.accessToken, tokens.accessToken);
  assert.notEqual(refreshed.refreshToken, tokens.refreshToken);
});

test('model endpoints require encrypted runtime configuration', async () => {
  const response = await worker.fetch(
    new Request('https://example.test/v1/wardrobe/analyze', {
      method: 'POST',
      body: '{}',
    }),
    {},
  );
  assert.equal(response.status, 503);
});

test('model endpoints reject an invalid bearer token before parsing input', async () => {
  const response = await worker.fetch(
    new Request('https://example.test/v1/wardrobe/analyze', {
      method: 'POST',
      headers: { Authorization: 'Bearer wrong-token' },
      body: '{}',
    }),
    { ARK_API_KEY: 'test-key', ...authEnvironment },
  );
  assert.equal(response.status, 401);
});

test('image validation rejects unsupported and oversized payloads', () => {
  assert.throws(
    () => __test.validateImage('image/svg+xml', 'AAAA'),
    (error) => error.status === 400,
  );
  const oversized = 'A'.repeat(Math.ceil((10 * 1024 * 1024 + 1) * 4 / 3));
  assert.throws(
    () => __test.validateImage('image/jpeg', oversized),
    (error) => error.status === 413,
  );
});

test('preorder input is constrained to allowed fields and limits', () => {
  const input = __test.normalizePreorderInput({
    item: { name: '测试衣服', injected: 'discarded' },
    wardrobe: [{ name: '已有衣服', secret: 'discarded' }],
    userInstruction: '请分析',
  });
  assert.deepEqual(input.item, { name: '测试衣服' });
  assert.deepEqual(input.wardrobe[0], { name: '已有衣服', parameters: {} });
  assert.equal(input.userInstruction, '请分析');
});

test('skincare health exposes independent Turbo configuration and disabled routes stop before model calls', async () => {
  const config = {
    image: {model:'legacy-image',enabled:true},
    preorder: {model:'legacy-text',enabled:true},
    kitchen: {model:'legacy-kitchen',enabled:false},
    skincare: {model:'doubao-seed-2-1-turbo-260628',enabled:false},
  };
  const env = {LIFEATLAS_FEATURE_CONFIG:JSON.stringify(config)};
  const health = await (await worker.fetch(new Request('https://example.test/health'), env)).json();
  assert.deepEqual(health.features, config);
  for (const action of ['identify','plan']) {
    const response = await worker.fetch(new Request(`https://example.test/v1/skincare/${action}`,{method:'POST',body:'{}'}),env);
    assert.equal(response.status,503);
    assert.equal((await response.json()).code,'FEATURE_DISABLED');
  }
});

// Range boundaries must survive proxy normalization; no invented boundary.
test('pants range boundaries survive normalization, including partial ranges and old scalar fields', () => {
  const result = __test.normalizeResult({category: '长裤', measurements: {hipCircumference: 100}, parameters: {
    hip_circumference_min: 96, hip_circumference_max: 104,
    thigh_circumference_min: 50, unknown: 999,
  }});
  assert.deepEqual(result.parameters, {hip_circumference_min: 96, hip_circumference_max: 104, thigh_circumference_min: 50});
  assert.equal(result.measurements.hipCircumference, 100);
});

test('one Ark call per plan, direct Turbo only, retain packaging and reject invented products', async t => {
  const env = {...authEnvironment, ARK_API_KEY: 'test'};
  const {accessToken} = await __test.issueTokenPair({
    username: env.LIFEATLAS_LOGIN_USERNAME, password: env.LIFEATLAS_LOGIN_PASSWORD,
    signingKey: env.LIFEATLAS_AUTH_SIGNING_KEY,
  });
  const invoke = (path, body, model) => worker.fetch(new Request('https://example.test/v1/skincare/' + path, {
    method: 'POST', headers: {Authorization: 'Bearer ' + accessToken}, body: JSON.stringify(body),
  }), {...env, ARK_SKINCARE_MODEL: model});
  const input = {profile:{goals:['保湿']}, products:[{id:'cream',name:'面霜',category:'面霜',
    ingredients:['甘油'],instructions:'按需涂于面部',evidence:'packaging',versionConfirmed:true,status:'使用中'}]};
  const calls = [];
  let productId = 'cream';
  t.mock.method(console, 'info', () => {});
  t.mock.method(globalThis, 'fetch', async (_, options) => {
    const request = JSON.parse(options.body);
    calls.push(request);
    const answer = Array.isArray(request.messages[1].content) ? {product:{name:'面霜'}} :
      {plan:{name:'日常',strategy:'保湿',morning:[{productId,amount:'适量',area:'面部',days:[1]}],evening:[]}};
    return Response.json({model:request.model, choices:[{message:{content:JSON.stringify(answer)}}]});
  });
  const first = await invoke('plan', input);
  assert.equal(first.status, 200);
  assert.equal((await first.json()).plan.morning[0].productId, 'cream');
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].thinking, {type:'disabled'});
  assert.deepEqual(calls[0].response_format, {type:'json_object'});
  assert.equal((await invoke('plan', input, 'another-model')).status, 200);
  assert.equal((await invoke('identify', {image:'data:image/jpeg;base64,AA=='})).status, 200);
  assert.equal(calls[1].thinking, undefined);
  assert.equal(calls[2].thinking, undefined);
  productId = 'invented';
  const invalid = await invoke('plan', input);
  assert.equal(invalid.status, 502);
  assert.equal((await invalid.json()).code, 'PLAN_INVALID');
  assert.equal(calls.length, 4);
});
