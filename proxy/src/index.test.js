import test from 'node:test';
import assert from 'node:assert/strict';
import {
  buildDashboardData,
  buildDashboardHTML,
  buildOpenRouterRequest,
  canRedeemInvite,
  ensureProxySchema,
  escapeHTML,
  normalizeInviteCode,
  sanitizeMetadata,
} from './index.js';

test('normalizeInviteCode uppercases and trims', () => {
  assert.equal(normalizeInviteCode('  beta-123  '), 'BETA-123');
});

test('sanitizeMetadata compacts and caps values', () => {
  const sanitized = sanitizeMetadata({ detail: 'line one\nline two', big: 'x'.repeat(300) });
  assert.equal(sanitized.detail, 'line one line two');
  assert.equal(sanitized.big.length, 200);
});

test('canRedeemInvite respects redemption limits', () => {
  assert.equal(canRedeemInvite({ redeemed_count: 0, max_redemptions: 1 }), true);
  assert.equal(canRedeemInvite({ redeemed_count: 1, max_redemptions: 1 }), false);
});

test('buildOpenRouterRequest injects managed auth header', () => {
  const request = buildOpenRouterRequest('{"model":"x"}', { OPENROUTER_API_KEY: 'secret-key' });
  assert.equal(request.headers.get('Authorization'), 'Bearer secret-key');
  assert.equal(request.headers.get('Content-Type'), 'application/json');
});


test('dashboard HTML escapes dangerous content', () => {
  const html = buildDashboardHTML({
    stats: {},
    derivedMetrics: {},
    coverage: {},
    summaryText: {},
    summaryRows: [{ install_id: '<script>', tester_label: 'A&B', requests: 1, last_seen: 'now' }],
    statusRows: [],
    toolPerfRows: [],
    requestRows: [],
    eventRows: [],
  });
  assert.equal(html.includes('<script>'), false);
  assert.equal(html.includes('&lt;script&gt;'), true);
  assert.equal(html.includes('A&amp;B'), true);
});

test('escapeHTML handles quotes', () => {
  assert.equal(escapeHTML(`"'&<>`), '&quot;&#39;&amp;&lt;&gt;');
});

test('buildDashboardData groups turn rows and pipeline summaries', () => {
  const requestRows = [
    {
      ts: '2026-03-17T12:00:02.000Z',
      install_id: 'abc',
      tester_label: 'Bryce',
      endpoint: '/api/v1/chat/completions',
      model: 'google/gemini-2.5-flash-lite',
      status: 200,
      latency_ms: 500,
      input_tok: 200,
      output_tok: 20,
      tools: null,
      error_msg: null,
      app_version: '1.0',
      build_number: '1',
      request_kind: 'food_mutation',
      prompt_mode: 'compact',
      history_count: 6,
      tool_count_exposed: 8,
      turn_id: 'child-turn',
      parent_turn_id: 'root-turn',
      request_role: 'submodel',
      item_count: 2,
      request_outcome: 'success',
    },
    {
      ts: '2026-03-17T12:00:00.000Z',
      install_id: 'abc',
      tester_label: 'Bryce',
      endpoint: '/api/v1/chat/completions',
      model: 'google/gemini-3-flash-preview',
      status: 200,
      latency_ms: 1000,
      input_tok: 3000,
      output_tok: 100,
      tools: '["log_food"]',
      error_msg: null,
      app_version: '1.0',
      build_number: '1',
      request_kind: 'food_mutation',
      prompt_mode: 'compact',
      history_count: 6,
      tool_count_exposed: 8,
      turn_id: 'root-turn',
      parent_turn_id: null,
      request_role: 'chat',
      item_count: 2,
      request_outcome: 'success',
    },
  ];
  const eventRows = [
    {
      ts: '2026-03-17T12:00:03.000Z',
      install_id: 'abc',
      tester_label: 'Bryce',
      event_type: 'food_pipeline_summary',
      app_version: '1.0',
      build_number: '1',
      metadata: JSON.stringify({
        turn_id: 'root-turn',
        flow_origin: 'chat',
        entry_mode: 'tool_call',
        terminal_outcome: 'logged',
        resolved_item_count: '2',
        logged_item_count: '2',
        llm_estimate_count: '1',
        source_mix: 'cache:1,llm_estimate:1',
        request_outcome: 'success',
      }),
    },
  ];

  const data = buildDashboardData(requestRows, eventRows);
  assert.equal(data.recentFoodTurns.length, 1);
  assert.equal(data.recentFoodTurns[0].turn_id, 'root-turn');
  assert.equal(data.recentFoodTurns[0].root_tokens, 3100);
  assert.equal(data.recentFoodTurns[0].submodel_tokens, 220);
  assert.equal(data.flowBreakdownRows[0].flow_origin, 'chat');
  assert.equal(data.terminalOutcomeRows[0].terminal_outcome, 'logged');
  assert.equal(data.pipelineStats.totalResolvedItems, 2);
  assert.equal(data.pipelineStats.totalLoggedItems, 2);
  assert.equal(data.coverage.turns.covered, 1);
  assert.equal(data.coverage.foodRoots.covered, 1);
  assert.equal(data.derivedMetrics.llmEstimateRate, 50);
});

test('buildDashboardData supports describe-only summary events without linked request rows', () => {
  const requestRows = [
    {
      ts: '2026-03-17T12:00:00.000Z',
      install_id: 'abc',
      tester_label: 'Bryce',
      endpoint: '/api/v1/chat/completions',
      model: 'google/gemini-3-flash-preview',
      status: 200,
      latency_ms: 1000,
      input_tok: 3000,
      output_tok: 100,
      tools: '["log_food"]',
      error_msg: null,
      app_version: '1.0',
      build_number: '1',
      request_kind: null,
      prompt_mode: 'compact',
      history_count: 6,
      tool_count_exposed: 8,
      turn_id: null,
      parent_turn_id: null,
      request_role: 'chat',
      item_count: 1,
      request_outcome: 'success',
    },
  ];
  const eventRows = [
    {
      ts: '2026-03-17T12:00:03.000Z',
      install_id: 'abc',
      tester_label: 'Bryce',
      event_type: 'food_pipeline_summary',
      app_version: '1.0',
      build_number: '1',
      metadata: JSON.stringify({
        turn_id: 'missing-root',
        flow_origin: 'describe',
        entry_mode: 'text',
        terminal_outcome: 'cancel_input',
        resolved_item_count: '1',
        source_mix: 'llm_estimate:1',
        llm_estimate_count: '1',
        request_outcome: 'success',
      }),
    },
  ];

  const data = buildDashboardData(requestRows, eventRows);
  assert.equal(data.coverage.requestKind.complete, false);
  assert.equal(data.coverage.turns.complete, false);
  assert.equal(data.coverage.foodRoots.complete, false);
  assert.equal(data.derivedMetrics.cacheHitRate, 0);
  assert.equal(data.derivedMetrics.llmEstimateRate, 100);
  assert.equal(data.derivedMetrics.foodTurnsPerResolvedItem, '1.00');
  assert.equal(data.requestKindRows.length, 0);
  assert.equal(data.recentFoodTurns.length, 1);
  assert.equal(data.recentFoodTurns[0].flow_origin, 'describe');
  assert.equal(data.terminalOutcomeRows[0].terminal_outcome, 'cancel_input');
});

test('buildDashboardData ignores impossible source mix totals', () => {
  const requestRows = [
    {
      ts: '2026-03-17T12:00:00.000Z',
      install_id: 'abc',
      tester_label: 'Bryce',
      endpoint: '/api/v1/chat/completions',
      model: 'google/gemini-3-flash-preview',
      status: 200,
      latency_ms: 1000,
      input_tok: 3000,
      output_tok: 100,
      tools: '["log_food"]',
      error_msg: null,
      app_version: '1.0',
      build_number: '1',
      request_kind: 'food_mutation',
      prompt_mode: 'compact',
      history_count: 6,
      tool_count_exposed: 8,
      turn_id: 'root-turn',
      parent_turn_id: null,
      request_role: 'chat',
      item_count: 1,
      request_outcome: 'success',
    },
  ];
  const eventRows = [
    {
      ts: '2026-03-17T12:00:03.000Z',
      install_id: 'abc',
      tester_label: 'Bryce',
      event_type: 'food_pipeline_summary',
      app_version: '1.0',
      build_number: '1',
      metadata: JSON.stringify({
        turn_id: 'root-turn',
        resolved_item_count: '1',
        logged_item_count: '1',
        source_mix: 'llm_estimate:2',
        llm_estimate_count: '1',
        request_outcome: 'success',
      }),
    },
  ];

  const data = buildDashboardData(requestRows, eventRows);
  assert.equal(data.pipelineStats.totalLoggedItems, 1);
  assert.equal(data.nutritionSourceRows.length, 0);
  assert.equal(data.derivedMetrics.llmEstimateRate, 100);
});

test('buildDashboardHTML renders derived metrics as dash when unavailable', () => {
  const html = buildDashboardHTML({
    stats: { totalRequests: 1, totalTokens: 10, errorRate: 0, avgLatency: 100, p95Latency: 100, rootSubSplit: '10 / 0' },
    derivedMetrics: { cacheHitRate: null, llmEstimateRate: null, validationRate: null, validationAdjustmentRate: null, foodTurnsPerResolvedItem: null },
    coverage: {
      requestKind: { covered: 0, total: 1 },
      turns: { covered: 0, total: 1 },
      foodSummary: { covered: 0, total: 1 },
      foodRoots: { covered: 0, total: 1 },
      correction: { covered: 0, total: 1 },
    },
    summaryText: {},
    summaryRows: [],
    statusRows: [],
    toolPerfRows: [],
    requestRows: [],
    eventRows: [],
    pipelineStats: {},
  });

  assert.equal(html.includes('Cache Hit Rate'), true);
  assert.equal(html.includes('Food Turns / Resolved Item'), true);
  assert.equal(html.includes('<td>—</td>'), true);
});

test('ensureProxySchema adds missing request log columns', async () => {
  const executed = [];
  const db = {
    prepare(sql) {
      executed.push(sql);
      return {
        all: async () => ({ results: [{ name: 'id' }, { name: 'install_id' }] }),
        run: async () => ({}),
      };
    },
  };

  await ensureProxySchema(db);
  assert.equal(executed.some((sql) => sql.includes('ALTER TABLE request_logs ADD COLUMN request_kind')), true);
});
