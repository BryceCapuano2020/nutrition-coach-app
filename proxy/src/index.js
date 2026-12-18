const OPENROUTER_URL = "https://openrouter.ai/api/v1/chat/completions";
let schemaReadyPromise = null;

const REQUEST_LOG_COLUMNS = {
  request_kind: "TEXT",
  prompt_mode: "TEXT",
  history_count: "INTEGER",
  tool_count_exposed: "INTEGER",
  turn_id: "TEXT",
  parent_turn_id: "TEXT",
  request_role: "TEXT",
  item_count: "INTEGER",
  request_outcome: "TEXT",
};

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    await ensureProxySchema(env.DB);

    if (request.method === "GET" && url.pathname === "/dashboard") {
      return handleDashboard(env, url);
    }

    if (request.method === "GET" && url.pathname === "/api/v1/register") {
      return handleGetRegistration(request, env);
    }

    if (request.method === "POST" && url.pathname === "/api/v1/register") {
      return handleRegister(request, env);
    }

    if (request.method === "POST" && url.pathname === "/api/v1/client-events") {
      return handleClientEvents(request, env, ctx);
    }

    if (request.method === "POST" && url.pathname === "/api/v1/chat/completions") {
      return handleChatCompletions(request, env, ctx);
    }

    return json({ message: "Not Found" }, 404);
  },
};

export async function ensureProxySchema(db) {
  if (!schemaReadyPromise) {
    schemaReadyPromise = (async () => {
      const info = await db.prepare(`PRAGMA table_info(request_logs)`).all();
      const existing = new Set((info.results || []).map((row) => row.name));
      for (const [name, type] of Object.entries(REQUEST_LOG_COLUMNS)) {
        if (!existing.has(name)) {
          await db.prepare(`ALTER TABLE request_logs ADD COLUMN ${name} ${type}`).run();
        }
      }
      await db.prepare(`CREATE INDEX IF NOT EXISTS idx_request_logs_turn ON request_logs(turn_id)`).run();
      await db.prepare(`CREATE INDEX IF NOT EXISTS idx_request_logs_parent_turn ON request_logs(parent_turn_id)`).run();
    })().catch((error) => {
      schemaReadyPromise = null;
      throw error;
    });
  }
  return schemaReadyPromise;
}

export function normalizeInviteCode(value) {
  return String(value ?? "").trim().toUpperCase();
}

export function escapeHTML(value) {
  return String(value ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

export function sanitizeMetadata(input) {
  if (!input || typeof input !== "object" || Array.isArray(input)) {
    return {};
  }

  const sanitized = {};
  for (const [rawKey, rawValue] of Object.entries(input).slice(0, 20)) {
    const key = String(rawKey).slice(0, 64);
    const value = String(rawValue ?? "")
      .replace(/\s+/g, " ")
      .trim()
      .slice(0, 200);
    sanitized[key] = value;
  }
  return sanitized;
}

export function canRedeemInvite(inviteRow) {
  if (!inviteRow) return false;
  return Number(inviteRow.redeemed_count ?? 0) < Number(inviteRow.max_redemptions ?? 1);
}

export function buildOpenRouterRequest(body, env) {
  return new Request(OPENROUTER_URL, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "Authorization": `Bearer ${env.OPENROUTER_API_KEY}`,
    },
    body,
  });
}


function parseJSONSafe(text, fallback) {
  try {
    return JSON.parse(text);
  } catch {
    return fallback;
  }
}

function numberOrZero(value) {
  const n = Number(value ?? 0);
  return Number.isFinite(n) ? n : 0;
}

function pstDay(ts) {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "America/Los_Angeles" }).format(new Date(ts));
}

function pct(numerator, denominator, digits = 1) {
  if (!denominator) return 0;
  return Number(((100 * numerator) / denominator).toFixed(digits));
}

function percentile(values, p) {
  if (!values.length) return null;
  const sorted = [...values].sort((a, b) => a - b);
  const idx = Math.min(sorted.length - 1, Math.max(0, Math.ceil((p / 100) * sorted.length) - 1));
  return sorted[idx];
}

function groupBy(rows, keyFn) {
  const map = new Map();
  for (const row of rows) {
    const key = keyFn(row);
    if (key == null) continue;
    if (!map.has(key)) map.set(key, []);
    map.get(key).push(row);
  }
  return map;
}

function summarizeRequestGroup(rows) {
  const count = rows.length;
  const totalInput = rows.reduce((sum, row) => sum + numberOrZero(row.input_tok), 0);
  const totalOutput = rows.reduce((sum, row) => sum + numberOrZero(row.output_tok), 0);
  const totalTokens = totalInput + totalOutput;
  const latencies = rows.map((row) => numberOrZero(row.latency_ms)).filter(Boolean);
  const errors = rows.filter((row) => numberOrZero(row.status) >= 400).length;
  return {
    count,
    totalInput,
    totalOutput,
    totalTokens,
    avgLatency: latencies.length ? Math.round(latencies.reduce((a, b) => a + b, 0) / latencies.length) : null,
    p50: percentile(latencies, 50),
    p95: percentile(latencies, 95),
    p99: percentile(latencies, 99),
    maxLatency: latencies.length ? Math.max(...latencies) : null,
    errorRate: pct(errors, count),
  };
}

function formatCoverage(covered, total) {
  return `${covered}/${total}`;
}

function parseCountMap(text) {
  const counts = {};
  for (const part of String(text || "").split(",")) {
    const [rawKey, rawValue] = part.split(":");
    const key = String(rawKey || "").trim();
    if (!key) continue;
    counts[key] = (counts[key] || 0) + numberOrZero(rawValue);
  }
  return counts;
}

function sumCounts(map) {
  return Object.values(map).reduce((sum, value) => sum + numberOrZero(value), 0);
}

const ROOT_REQUEST_ROLES = new Set(["chat", "describe", "coach"]);

export function buildDashboardData(rawRequestRows, rawEventRows) {
  const requestRows = [...rawRequestRows]
    .map((row) => {
      const parsedTools = parseJSONSafe(row.tools, []);
      return { ...row, tools_json: Array.isArray(parsedTools) ? parsedTools : [] };
    })
    .sort((a, b) => String(b.ts).localeCompare(String(a.ts)));
  const eventRows = [...rawEventRows].sort((a, b) => String(b.ts).localeCompare(String(a.ts))).map((row) => ({
    ...row,
    metadata_json: parseJSONSafe(row.metadata, {}),
  }));
  const now = Date.now();
  const ms24h = 24 * 3600 * 1000;
  const last24Rows = requestRows.filter((row) => now - Date.parse(row.ts) <= ms24h);
  const prev24Rows = requestRows.filter((row) => {
    const age = now - Date.parse(row.ts);
    return age > ms24h && age <= 2 * ms24h;
  });
  const statsSummary = summarizeRequestGroup(requestRows);
  const rootRows = requestRows.filter((row) => ROOT_REQUEST_ROLES.has(row.request_role));
  const submodelRows = requestRows.filter((row) => row.request_role === "submodel");
  const foodEvents = eventRows.filter((row) => row.event_type === "food_pipeline_summary");
  const correctionEvents = eventRows.filter((row) => row.event_type === "correction_path_chosen");
  const safetyEvents = eventRows.filter((row) => row.event_type === "tool_safety_warning");

  const rootRowsWithTurnID = rootRows.filter((row) => row.turn_id);
  const rootRowsWithRequestKind = rootRows.filter((row) => row.turn_id && row.request_kind);
  const rootedTurnIDs = new Set(rootRowsWithTurnID.map((row) => row.turn_id));
  const pipelineEventsWithTurnID = foodEvents.filter((row) => row.metadata_json?.turn_id);
  const correctionEventsWithTurnID = correctionEvents.filter((row) => row.metadata_json?.turn_id);
  const coveredPipelineEvents = pipelineEventsWithTurnID.filter((row) => rootedTurnIDs.has(String(row.metadata_json.turn_id)));
  const coveredCorrectionEvents = correctionEventsWithTurnID.filter((row) => rootedTurnIDs.has(String(row.metadata_json.turn_id)));

  const sourceCounts = {};
  const flowBreakdownMap = new Map();
  const terminalOutcomeMap = new Map();
  let totalFoodTurns = 0;
  let totalParsedItems = 0;
  let totalResolvedItems = 0;
  let totalLoggedItems = 0;
  let totalHandoffItems = 0;
  let totalCacheHits = 0;
  let totalLLMFallbacks = 0;
  let totalValidationRequested = 0;
  let totalValidationAdjusted = 0;
  let totalCorrectionLike = 0;
  let destructiveCorrectionCount = 0;
  let deleteWithoutCount = 0;
  for (const event of foodEvents) {
    const meta = event.metadata_json || {};
    const flowOrigin = String(meta.flow_origin || (meta.request_kind === "food_describe" ? "describe" : "chat"));
    const entryMode = String(meta.entry_mode || (flowOrigin === "describe" ? (meta.prompt_mode === "describe_image" ? "image" : "text") : "tool_call"));
    const terminalOutcome = String(meta.terminal_outcome || "logged");
    const parseItemCount = numberOrZero(meta.parse_item_count || meta.item_count);
    const resolvedItemCount = numberOrZero(meta.resolved_item_count || meta.item_count);
    const loggedItemCount = numberOrZero(meta.logged_item_count || meta.item_count);
    const handoffItemCount = numberOrZero(meta.handoff_item_count);
    const validationRequestedCount = numberOrZero(meta.validation_requested_count || meta.validation_count);
    const validationAdjustedCount = numberOrZero(meta.validation_adjusted_count);

    totalFoodTurns += 1;
    totalParsedItems += parseItemCount;
    totalResolvedItems += resolvedItemCount;
    totalLoggedItems += loggedItemCount;
    totalHandoffItems += handoffItemCount;
    totalCacheHits += numberOrZero(meta.cache_hits);
    totalLLMFallbacks += numberOrZero(meta.llm_estimate_count);
    totalValidationRequested += validationRequestedCount;
    totalValidationAdjusted += validationAdjustedCount;

    const flowKey = `${flowOrigin}|${entryMode}`;
    if (!flowBreakdownMap.has(flowKey)) {
      flowBreakdownMap.set(flowKey, { flow_origin: flowOrigin, entry_mode: entryMode, turns: 0, resolved_items: 0, logged_items: 0, handoff_items: 0 });
    }
    const flowRow = flowBreakdownMap.get(flowKey);
    flowRow.turns += 1;
    flowRow.resolved_items += resolvedItemCount;
    flowRow.logged_items += loggedItemCount;
    flowRow.handoff_items += handoffItemCount;

    if (!terminalOutcomeMap.has(terminalOutcome)) {
      terminalOutcomeMap.set(terminalOutcome, { terminal_outcome: terminalOutcome, count: 0, resolved_items: 0, logged_items: 0, handoff_items: 0 });
    }
    const outcomeRow = terminalOutcomeMap.get(terminalOutcome);
    outcomeRow.count += 1;
    outcomeRow.resolved_items += resolvedItemCount;
    outcomeRow.logged_items += loggedItemCount;
    outcomeRow.handoff_items += handoffItemCount;

    const eventSourceCounts = parseCountMap(meta.source_mix);
    const eventSourceTotal = sumCounts(eventSourceCounts);
    if (eventSourceTotal <= resolvedItemCount) {
      for (const [key, value] of Object.entries(eventSourceCounts)) {
        sourceCounts[key] = (sourceCounts[key] || 0) + numberOrZero(value);
      }
    }
  }
  for (const event of coveredCorrectionEvents) {
    const meta = event.metadata_json || {};
    if (meta.correction_like === "true") totalCorrectionLike += 1;
    if (meta.destructive_tool_used === "true") destructiveCorrectionCount += 1;
    deleteWithoutCount += numberOrZero(meta.delete_without_count);
  }

  const dailyRows = Array.from(groupBy(requestRows.filter((row) => now - Date.parse(row.ts) <= 14 * ms24h), (row) => pstDay(row.ts)).entries())
    .map(([day, rows]) => ({
      day,
      requests: rows.length,
      tokens: rows.reduce((sum, row) => sum + numberOrZero(row.input_tok) + numberOrZero(row.output_tok), 0),
      active_users: new Set(rows.map((row) => row.install_id)).size,
      errors: rows.filter((row) => numberOrZero(row.status) >= 400).length,
    }))
    .sort((a, b) => b.day.localeCompare(a.day));

  const perUserDailyRows = Array.from(groupBy(requestRows.filter((row) => now - Date.parse(row.ts) <= 7 * ms24h), (row) => `${row.tester_label || row.install_id?.slice(0, 8) || "unknown"}|${pstDay(row.ts)}`).entries())
    .map(([key, rows]) => {
      const [user, day] = key.split("|");
      return {
        user,
        day,
        requests: rows.length,
        tokens: rows.reduce((sum, row) => sum + numberOrZero(row.input_tok) + numberOrZero(row.output_tok), 0),
      };
    })
    .sort((a, b) => b.day.localeCompare(a.day) || b.tokens - a.tokens);

  const endpointPerfRows = Array.from(groupBy(requestRows, (row) => row.endpoint).entries())
    .map(([endpoint, rows]) => {
      const summary = summarizeRequestGroup(rows);
      return {
        endpoint,
        cnt: rows.length,
        avg_latency: summary.avgLatency,
        max_latency: summary.maxLatency,
        avg_input: Math.round(rows.reduce((sum, row) => sum + numberOrZero(row.input_tok), 0) / rows.length),
        avg_output: Math.round(rows.reduce((sum, row) => sum + numberOrZero(row.output_tok), 0) / rows.length),
        error_pct: summary.errorRate,
      };
    })
    .sort((a, b) => b.cnt - a.cnt);

  const toolPerfMap = new Map();
  for (const row of requestRows) {
    const tools = Array.isArray(row.tools_json) ? row.tools_json : parseJSONSafe(row.tools, []);
    for (const tool of tools) {
      if (!toolPerfMap.has(tool)) toolPerfMap.set(tool, []);
      toolPerfMap.get(tool).push(row);
    }
  }
  const toolPerfRows = Array.from(toolPerfMap.entries()).map(([tool, rows]) => {
    const summary = summarizeRequestGroup(rows);
    return {
      tool,
      uses: rows.length,
      avg_latency: summary.avgLatency,
      avg_tokens: Math.round(summary.totalTokens / rows.length),
    };
  }).sort((a, b) => b.uses - a.uses).slice(0, 20);

  const versionRows = Array.from(groupBy(requestRows, (row) => `${row.app_version || "—"}|${row.build_number || "—"}`).entries())
    .map(([key, rows]) => {
      const [app_version, build_number] = key.split("|");
      const summary = summarizeRequestGroup(rows);
      return {
        app_version,
        build_number,
        requests: rows.length,
        total_tokens: summary.totalTokens,
        avg_tokens_per_request: rows.length ? Math.round(summary.totalTokens / rows.length) : 0,
        p95_latency: summary.p95,
        error_rate: summary.errorRate,
        pct: pct(rows.length, requestRows.length),
      };
    })
    .sort((a, b) => b.requests - a.requests);

  const summaryRows = Array.from(groupBy(requestRows, (row) => `${row.install_id}|${row.tester_label || ""}`).entries())
    .map(([key, rows]) => {
      const [install_id, tester_label] = key.split("|");
      return {
        install_id,
        tester_label: tester_label || null,
        requests: rows.length,
        total_tokens: rows.reduce((sum, row) => sum + numberOrZero(row.input_tok) + numberOrZero(row.output_tok), 0),
        last_seen: rows[0]?.ts || null,
      };
    })
    .sort((a, b) => b.requests - a.requests);

  const statusRows = Array.from(groupBy(requestRows, (row) => String(row.status)).entries())
    .map(([status, rows]) => ({ status, count: rows.length }))
    .sort((a, b) => b.count - a.count);

  const requestKindRows = Array.from(groupBy(rootRowsWithRequestKind, (row) => row.request_kind).entries())
    .map(([request_kind, rows]) => {
      const summary = summarizeRequestGroup(rows);
      const rowTurnIDs = new Set(rows.map((row) => row.turn_id));
      const subRows = requestRows.filter((row) => row.request_role === "submodel" && row.parent_turn_id && rowTurnIDs.has(row.parent_turn_id));
      const rootTokens = rows.reduce((sum, row) => sum + numberOrZero(row.input_tok) + numberOrZero(row.output_tok), 0);
      const subTokens = subRows.reduce((sum, row) => sum + numberOrZero(row.input_tok) + numberOrZero(row.output_tok), 0);
      return {
        request_kind,
        count: rows.length,
        avg_total_tokens: rows.length ? Math.round((rootTokens + subTokens) / rows.length) : 0,
        avg_root_tokens: rows.length ? Math.round(rootTokens / rows.length) : 0,
        avg_submodel_tokens: rows.length ? Math.round(subTokens / rows.length) : 0,
        avg_latency: summary.avgLatency,
        error_rate: summary.errorRate,
      };
    })
    .sort((a, b) => b.count - a.count);

  const latencyRows = [];
  for (const [endpoint, rows] of groupBy(requestRows, (row) => row.endpoint).entries()) {
    const summary = summarizeRequestGroup(rows);
    latencyRows.push({ group: `endpoint:${endpoint}`, count: rows.length, p50: summary.p50, p95: summary.p95, p99: summary.p99, avg_latency: summary.avgLatency });
  }
  for (const [request_kind, rows] of groupBy(rootRowsWithRequestKind, (row) => row.request_kind).entries()) {
    const summary = summarizeRequestGroup(rows);
    latencyRows.push({ group: `request_kind:${request_kind}`, count: rows.length, p50: summary.p50, p95: summary.p95, p99: summary.p99, avg_latency: summary.avgLatency });
  }
  latencyRows.sort((a, b) => numberOrZero(b.p95) - numberOrZero(a.p95));

  const recentFoodTurns = foodEvents
    .map((event) => {
      const meta = event.metadata_json || {};
      const turn_id = meta.turn_id || null;
      const rows = turn_id
        ? requestRows.filter((row) => row.turn_id === turn_id || row.parent_turn_id === turn_id)
        : [];
      const toolNames = Array.from(new Set(rows.flatMap((row) => row.tools_json || [])));
      const rootRowsForTurn = rows.filter((row) => ROOT_REQUEST_ROLES.has(row.request_role));
      const subRowsForTurn = rows.filter((row) => row.request_role === "submodel");
      return {
        turn_id: turn_id || "—",
        ts: event.ts,
        flow_origin: meta.flow_origin || (meta.request_kind === "food_describe" ? "describe" : "chat"),
        entry_mode: meta.entry_mode || ((meta.request_kind === "food_describe" || meta.request_role === "describe") ? (meta.prompt_mode === "describe_image" ? "image" : "text") : "tool_call"),
        request_kind: meta.request_kind || (rootRowsForTurn[0]?.request_kind) || "—",
        terminal_outcome: meta.terminal_outcome || "logged",
        tool_combo: toolNames.join("+") || meta.tool_combo || "—",
        root_tokens: rootRowsForTurn.reduce((sum, row) => sum + numberOrZero(row.input_tok) + numberOrZero(row.output_tok), 0),
        submodel_tokens: subRowsForTurn.reduce((sum, row) => sum + numberOrZero(row.input_tok) + numberOrZero(row.output_tok), 0),
        parse_item_count: numberOrZero(meta.parse_item_count || meta.item_count),
        resolved_item_count: numberOrZero(meta.resolved_item_count || meta.item_count),
        logged_item_count: numberOrZero(meta.logged_item_count || meta.item_count),
        source_mix: meta.source_mix || "—",
        latency_ms: rows.reduce((sum, row) => sum + numberOrZero(row.latency_ms), 0),
        outcome: meta.request_outcome || (rows.some((row) => numberOrZero(row.status) >= 400) ? "error" : "success"),
      };
    })
    .sort((a, b) => String(b.ts).localeCompare(String(a.ts)))
    .slice(0, 20);

  const errorMsgRows = Array.from(groupBy(requestRows.filter((row) => row.error_msg), (row) => row.error_msg).entries())
    .map(([error_msg, rows]) => ({ error_msg, cnt: rows.length, last_seen: rows[0]?.ts }))
    .sort((a, b) => b.cnt - a.cnt)
    .slice(0, 10);

  const nutritionSourceRows = Object.entries(sourceCounts)
    .map(([source, count]) => ({ source, count, pct: totalResolvedItems ? pct(count, totalResolvedItems) : null }))
    .sort((a, b) => b.count - a.count);

  const flowBreakdownRows = Array.from(flowBreakdownMap.values())
    .sort((a, b) => b.turns - a.turns || a.flow_origin.localeCompare(b.flow_origin));
  const terminalOutcomeRows = Array.from(terminalOutcomeMap.values())
    .sort((a, b) => b.count - a.count || a.terminal_outcome.localeCompare(b.terminal_outcome));

  const correctionRows = Array.from(groupBy(coveredCorrectionEvents, (row) => row.metadata_json?.tool_combo || "—").entries())
    .map(([tool_combo, rows]) => ({
      tool_combo,
      count: rows.length,
      destructive_count: rows.filter((row) => row.metadata_json?.destructive_tool_used === "true").length,
      delete_without_count: rows.reduce((sum, row) => sum + numberOrZero(row.metadata_json?.delete_without_count), 0),
    }))
    .sort((a, b) => b.count - a.count);

  const coverage = {
    requestKind: {
      covered: rootRowsWithRequestKind.length,
      total: rootRows.length,
      complete: rootRows.length > 0 && rootRowsWithRequestKind.length === rootRows.length,
    },
    turns: {
      covered: rootRowsWithTurnID.length,
      total: rootRows.length,
      complete: rootRows.length > 0 && rootRowsWithTurnID.length === rootRows.length,
    },
    foodSummary: {
      covered: pipelineEventsWithTurnID.length,
      total: foodEvents.length,
      complete: foodEvents.length > 0 && pipelineEventsWithTurnID.length === foodEvents.length,
    },
    foodRoots: {
      covered: coveredPipelineEvents.length,
      total: foodEvents.length,
      complete: foodEvents.length > 0 && coveredPipelineEvents.length === foodEvents.length,
    },
    correction: {
      covered: coveredCorrectionEvents.length,
      total: correctionEvents.length,
      complete: correctionEvents.length > 0 && coveredCorrectionEvents.length === correctionEvents.length,
    },
  };

  const derivedMetrics = {
    cacheHitRate: totalResolvedItems > 0 ? pct(totalCacheHits, totalResolvedItems) : null,
    llmEstimateRate: totalResolvedItems > 0 ? pct(totalLLMFallbacks, totalResolvedItems) : null,
    validationRate: totalResolvedItems > 0 ? pct(totalValidationRequested, totalResolvedItems) : null,
    validationAdjustmentRate: totalValidationRequested > 0 ? pct(totalValidationAdjusted, totalValidationRequested) : null,
    foodTurnsPerResolvedItem: totalResolvedItems > 0 ? (totalFoodTurns / totalResolvedItems).toFixed(2) : null,
  };

  const foodEventsLast24h = foodEvents.filter((row) => now - Date.parse(row.ts) <= ms24h);
  const foodEventsPrev24h = foodEvents.filter((row) => {
    const age = now - Date.parse(row.ts);
    return age > ms24h && age <= 2 * ms24h;
  });
  const stats = {
    totalRequests: requestRows.length,
    totalTokens: statsSummary.totalTokens,
    errorRate: statsSummary.errorRate,
    avgLatency: statsSummary.avgLatency,
    p95Latency: statsSummary.p95,
    rootSubSplit: `${rootRows.reduce((s, r) => s + numberOrZero(r.input_tok) + numberOrZero(r.output_tok), 0).toLocaleString()} / ${submodelRows.reduce((s, r) => s + numberOrZero(r.input_tok) + numberOrZero(r.output_tok), 0).toLocaleString()}`,
    last24h: last24Rows.length,
    activeUsers7d: new Set(requestRows.filter((row) => now - Date.parse(row.ts) <= 7 * ms24h).map((row) => row.install_id)).size,
  };

  const summaryText = {
    changed24h: [
      `requests=${last24Rows.length} (prev=${prev24Rows.length})`,
      `tokens=${summarizeRequestGroup(last24Rows).totalTokens.toLocaleString()} (prev=${summarizeRequestGroup(prev24Rows).totalTokens.toLocaleString()})`,
      `avg_tokens_per_request=${last24Rows.length ? Math.round(summarizeRequestGroup(last24Rows).totalTokens / last24Rows.length) : 0}`,
      `p95_latency=${summarizeRequestGroup(last24Rows).p95 ?? "—"}ms`,
      `error_rate=${summarizeRequestGroup(last24Rows).errorRate}%`,
      `food_turns=${foodEventsLast24h.length} (prev=${foodEventsPrev24h.length})`,
    ],
    regressions: [
      terminalOutcomeRows.find((row) => row.terminal_outcome === "parse_error") ? `parse_errors=${terminalOutcomeRows.find((row) => row.terminal_outcome === "parse_error").count}` : null,
      terminalOutcomeRows.find((row) => row.terminal_outcome === "resolve_error") ? `resolve_errors=${terminalOutcomeRows.find((row) => row.terminal_outcome === "resolve_error").count}` : null,
      terminalOutcomeRows.find((row) => row.terminal_outcome === "save_error") ? `save_errors=${terminalOutcomeRows.find((row) => row.terminal_outcome === "save_error").count}` : null,
    ].filter(Boolean),
    opportunities: [
      terminalOutcomeRows.find((row) => row.terminal_outcome === "cancel_input") ? `cancel_input=${terminalOutcomeRows.find((row) => row.terminal_outcome === "cancel_input").count}` : null,
      terminalOutcomeRows.find((row) => row.terminal_outcome === "cancel_review") ? `cancel_review=${terminalOutcomeRows.find((row) => row.terminal_outcome === "cancel_review").count}` : null,
      derivedMetrics.llmEstimateRate != null ? `llm_estimate_items=${totalLLMFallbacks}` : null,
    ].filter(Boolean),
    accuracyWatchouts: [
      nutritionSourceRows.find((row) => row.source === "llm_estimate" || row.source === "llm_estimate+validated") ? `llm_estimate_share=${nutritionSourceRows.find((row) => row.source === "llm_estimate" || row.source === "llm_estimate+validated").pct}%` : null,
      derivedMetrics.validationAdjustmentRate != null ? `validation_adjustment_rate=${derivedMetrics.validationAdjustmentRate}%` : null,
      coverage.correction.complete && destructiveCorrectionCount ? `destructive_correction_turns=${destructiveCorrectionCount}` : null,
      coverage.correction.complete && deleteWithoutCount ? `delete_without_count=${deleteWithoutCount}` : null,
    ].filter(Boolean),
  };

  return {
    stats,
    derivedMetrics,
    coverage,
    summaryText,
    dailyRows,
    perUserDailyRows,
    endpointPerfRows,
    toolPerfRows,
    requestKindRows,
    nutritionSourceRows,
    flowBreakdownRows,
    terminalOutcomeRows,
    correctionRows,
    versionRows,
    summaryRows,
    statusRows,
    latencyRows,
    recentFoodTurns,
    requestRows: requestRows.slice(0, 40),
    eventRows: eventRows.slice(0, 40),
    errorMsgRows,
    pipelineStats: {
      totalFoodTurns,
      totalParsedItems,
      totalResolvedItems,
      totalLoggedItems,
      totalHandoffItems,
      totalCacheHits,
      totalLLMFallbacks,
      totalValidationRequested,
      totalValidationAdjusted,
      correctionLike: totalCorrectionLike,
      destructiveCorrectionCount,
      deleteWithoutCount,
      safetyWarnings: safetyEvents.length,
    },
  };
}

export function buildDashboardHTML({
  stats = {},
  derivedMetrics = {},
  coverage = {},
  summaryText = {},
  dailyRows = [],
  perUserDailyRows = [],
  endpointPerfRows = [],
  toolPerfRows = [],
  requestKindRows = [],
  nutritionSourceRows = [],
  flowBreakdownRows = [],
  terminalOutcomeRows = [],
  correctionRows = [],
  errorMsgRows = [],
  versionRows = [],
  summaryRows = [],
  statusRows = [],
  latencyRows = [],
  recentFoodTurns = [],
  requestRows = [],
  eventRows = [],
  pipelineStats = {},
}) {
  const todayPST = new Date(Date.now() - 8 * 3600 * 1000).toISOString().slice(0, 10);

  const table = (headers, rows, renderRow, rowClass) => {
    const head = headers.map((h) => `<th>${escapeHTML(h)}</th>`).join("");
    const body = rows.length === 0
      ? `<tr><td colspan="${headers.length}">No data yet.</td></tr>`
      : rows.map((r) => {
          const cls = rowClass ? rowClass(r) : "";
          return `<tr${cls ? ` class="${cls}"` : ""}>${renderRow(r).map((c) => `<td>${c ?? ""}</td>`).join("")}</tr>`;
        }).join("");
    return `<table><thead><tr>${head}</tr></thead><tbody>${body}</tbody></table>`;
  };

  const errorPctCell = (pct) => {
    const n = parseFloat(pct) || 0;
    if (n > 5) return `<span class="err-high">${escapeHTML(String(pct))}%</span>`;
    if (n > 1) return `<span class="err-med">${escapeHTML(String(pct))}%</span>`;
    return `${escapeHTML(String(pct ?? 0))}%`;
  };

  const statCard = (label, value) =>
    `<div class="stat-card"><div class="stat-val">${escapeHTML(String(value))}</div><div class="stat-label">${escapeHTML(label)}</div></div>`;

  const coverageText = (value) => value ? formatCoverage(value.covered, value.total) : "—";

  const statsBar = `<div class="stats-bar">
    ${statCard("Total Requests", (stats.totalRequests ?? 0).toLocaleString())}
    ${statCard("Total Tokens", (stats.totalTokens ?? 0).toLocaleString())}
    ${statCard("Error Rate", (stats.errorRate ?? 0) + "%")}
    ${statCard("Avg Latency (ms)", stats.avgLatency ?? "—")}
    ${statCard("P95 Latency (ms)", stats.p95Latency ?? "—")}
    ${statCard("Root/Submodel Tok", stats.rootSubSplit ?? "—")}
  </div>`;

  const summaryBlock = (title, lines) => `
<h2>${escapeHTML(title)}</h2>
<table><tbody>${(lines?.length ? lines : ["No data yet."]).map((line) => `<tr><td><code>${escapeHTML(line)}</code></td></tr>`).join("")}</tbody></table>`;

  return `<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Nutrition Proxy Dashboard</title>
<style>
  body { font-family: system-ui, sans-serif; margin: 2rem; background: #f5f5f5; color: #222; }
  h1 { margin-bottom: 0.25rem; }
  .subtitle { color: #666; margin-bottom: 1.5rem; font-size: 0.9rem; }
  h2 { margin-top: 2rem; margin-bottom: 0.5rem; font-size: 1rem; text-transform: uppercase; letter-spacing: 0.05em; color: #555; }
  table { border-collapse: collapse; width: 100%; background: #fff; border-radius: 8px; overflow: hidden; box-shadow: 0 1px 3px rgba(0,0,0,0.1); margin-bottom: 1.5rem; }
  th { background: #333; color: #fff; text-align: left; padding: 0.6rem 0.8rem; font-size: 0.85rem; }
  td { padding: 0.55rem 0.8rem; font-size: 0.85rem; border-top: 1px solid #eee; }
  tr:hover td { background: #f9f9f9; }
  tr.today td { background: #fffbe6; }
  .error { color: #c00; }
  .err-high { color: #c00; font-weight: 600; }
  .err-med { color: #b8860b; font-weight: 500; }
  .stats-bar { display: flex; gap: 1rem; flex-wrap: wrap; margin-bottom: 2rem; }
  .stat-card { background: #fff; border-radius: 8px; box-shadow: 0 1px 3px rgba(0,0,0,0.1); padding: 1rem 1.25rem; min-width: 130px; }
  .stat-val { font-size: 1.5rem; font-weight: 700; color: #111; }
  .stat-label { font-size: 0.75rem; color: #666; margin-top: 0.25rem; text-transform: uppercase; letter-spacing: 0.04em; }
  code { white-space: pre-wrap; }
</style>
</head>
<body>
<h1>Nutrition Proxy Dashboard</h1>
<p class="subtitle">Generated ${new Date().toISOString()}</p>

${statsBar}

${summaryBlock("What Changed In The Last 24h", summaryText.changed24h)}
${summaryBlock("Biggest Regressions", summaryText.regressions)}
${summaryBlock("Top Opportunities", summaryText.opportunities)}
${summaryBlock("Accuracy Watchouts", summaryText.accuracyWatchouts)}

<h2>Derived Metrics</h2>
${table(
  ["Metric", "Value", "Coverage"],
  [
    { label: "Cache Hit Rate", value: derivedMetrics.cacheHitRate != null ? `${derivedMetrics.cacheHitRate}%` : "—", coverage: coverageText(coverage.foodSummary) },
    { label: "LLM Estimate Rate", value: derivedMetrics.llmEstimateRate != null ? `${derivedMetrics.llmEstimateRate}%` : "—", coverage: coverageText(coverage.foodSummary) },
    { label: "Validation Rate", value: derivedMetrics.validationRate != null ? `${derivedMetrics.validationRate}%` : "—", coverage: coverageText(coverage.foodSummary) },
    { label: "Validation Adjustment Rate", value: derivedMetrics.validationAdjustmentRate != null ? `${derivedMetrics.validationAdjustmentRate}%` : "—", coverage: coverageText(coverage.foodSummary) },
    { label: "Food Turns / Resolved Item", value: derivedMetrics.foodTurnsPerResolvedItem ?? "—", coverage: coverageText(coverage.foodSummary) },
  ],
  (r) => [escapeHTML(r.label), escapeHTML(r.value), escapeHTML(r.coverage)],
)}

<h2>Coverage</h2>
${table(
  ["Metric Family", "Covered", "Total", "Coverage"],
  [
    { label: "Root turns with request kind", covered: coverage.requestKind?.covered ?? 0, total: coverage.requestKind?.total ?? 0, pct: coverage.requestKind?.total ? `${pct(coverage.requestKind.covered, coverage.requestKind.total)}%` : "—" },
    { label: "Root turns with turn ID", covered: coverage.turns?.covered ?? 0, total: coverage.turns?.total ?? 0, pct: coverage.turns?.total ? `${pct(coverage.turns.covered, coverage.turns.total)}%` : "—" },
    { label: "Food summaries with turn ID", covered: coverage.foodSummary?.covered ?? 0, total: coverage.foodSummary?.total ?? 0, pct: coverage.foodSummary?.total ? `${pct(coverage.foodSummary.covered, coverage.foodSummary.total)}%` : "—" },
    { label: "Food summaries linked to root turns", covered: coverage.foodRoots?.covered ?? 0, total: coverage.foodRoots?.total ?? 0, pct: coverage.foodRoots?.total ? `${pct(coverage.foodRoots.covered, coverage.foodRoots.total)}%` : "—" },
    { label: "Correction events linked to root turns", covered: coverage.correction?.covered ?? 0, total: coverage.correction?.total ?? 0, pct: coverage.correction?.total ? `${pct(coverage.correction.covered, coverage.correction.total)}%` : "—" },
  ],
  (r) => [escapeHTML(r.label), escapeHTML(r.covered), escapeHTML(r.total), escapeHTML(r.pct)],
)}

<h2>Daily Activity (PST, last 14 days)</h2>
${table(
  ["Date (PST)", "Requests", "Total Tokens", "Active Users", "Errors"],
  dailyRows,
  (r) => [
    escapeHTML(r.day) + (r.day === todayPST ? ' <em style="color:#888;font-size:0.75em">(today)</em>' : ""),
    escapeHTML(r.requests),
    escapeHTML((r.tokens ?? 0).toLocaleString()),
    escapeHTML(r.active_users),
    escapeHTML(r.errors ?? 0),
  ],
  (r) => r.day === todayPST ? "today" : "",
)}

<h2>Per-User Daily Tokens (PST, last 7 days)</h2>
${table(
  ["User", "Day", "Requests", "Tokens"],
  perUserDailyRows,
  (r) => [
    escapeHTML(r.user),
    escapeHTML(r.day),
    escapeHTML(r.requests),
    escapeHTML((r.tokens ?? 0).toLocaleString()),
  ],
)}

<h2>Request Kinds</h2>
<p class="subtitle">Coverage: ${escapeHTML(coverageText(coverage.requestKind))} root turns</p>
${table(
  ["Request Kind", "Count", "Avg Total Tok", "Avg Root Tok", "Avg Sub Tok", "Avg Latency", "Error Rate"],
  requestKindRows,
  (r) => [
    escapeHTML(r.request_kind),
    escapeHTML(r.count),
    escapeHTML(r.avg_total_tokens ?? "—"),
    escapeHTML(r.avg_root_tokens ?? "—"),
    escapeHTML(r.avg_submodel_tokens ?? "—"),
    escapeHTML(r.avg_latency ?? "—"),
    errorPctCell(r.error_rate),
  ],
)}

<h2>Request Performance by Endpoint</h2>
${table(
  ["Endpoint", "Count", "Avg Latency (ms)", "Max Latency", "Avg Input Tok", "Avg Output Tok", "Error Rate"],
  endpointPerfRows,
  (r) => [
    escapeHTML(r.endpoint),
    escapeHTML(r.cnt),
    escapeHTML(r.avg_latency ?? "—"),
    escapeHTML(r.max_latency ?? "—"),
    escapeHTML(r.avg_input ?? "—"),
    escapeHTML(r.avg_output ?? "—"),
    errorPctCell(r.error_pct),
  ],
)}

<h2>Nutrition Pipeline</h2>
<p class="subtitle">Coverage: ${escapeHTML(coverageText(coverage.foodSummary))} food summaries with turn IDs</p>
${table(
  ["Flow", "Entry", "Turns", "Resolved Items", "Logged Items", "Handoff Items"],
  flowBreakdownRows,
  (r) => [
    escapeHTML(r.flow_origin),
    escapeHTML(r.entry_mode),
    escapeHTML(r.turns),
    escapeHTML(r.resolved_items),
    escapeHTML(r.logged_items),
    escapeHTML(r.handoff_items),
  ],
)}
${table(
  ["Terminal Outcome", "Count", "Resolved Items", "Logged Items", "Handoff Items"],
  terminalOutcomeRows,
  (r) => [
    escapeHTML(r.terminal_outcome),
    escapeHTML(r.count),
    escapeHTML(r.resolved_items),
    escapeHTML(r.logged_items),
    escapeHTML(r.handoff_items),
  ],
)}
${table(
  ["Source", "Count", "Share"],
  nutritionSourceRows,
  (r) => [escapeHTML(r.source), escapeHTML(r.count), r.pct == null ? "—" : `${escapeHTML(String(r.pct))}%`],
)}
${table(
  ["Pipeline Metric", "Value"],
  [
    { label: "Food turns", value: pipelineStats.totalFoodTurns },
    { label: "Parsed items", value: pipelineStats.totalParsedItems },
    { label: "Resolved items", value: pipelineStats.totalResolvedItems },
    { label: "Logged items", value: pipelineStats.totalLoggedItems },
    { label: "Handoff items", value: pipelineStats.totalHandoffItems },
    { label: "Cache hits", value: pipelineStats.totalCacheHits },
    { label: "LLM estimate items", value: pipelineStats.totalLLMFallbacks },
    { label: "Validation requested", value: pipelineStats.totalValidationRequested },
    { label: "Validation adjusted", value: pipelineStats.totalValidationAdjusted },
  ],
  (r) => [escapeHTML(r.label), escapeHTML(r.value)],
)}

<h2>Per-Tool Performance</h2>
${table(
  ["Tool", "Uses", "Avg Latency (ms)", "Avg Total Tokens"],
  toolPerfRows,
  (r) => [
    escapeHTML(r.tool),
    escapeHTML(r.uses),
    escapeHTML(r.avg_latency ?? "—"),
    escapeHTML(r.avg_tokens ?? "—"),
  ],
)}

<h2>Correction Safety</h2>
<p class="subtitle">Coverage: ${escapeHTML(coverageText(coverage.correction))} correction events linked to root turns</p>
${table(
  ["Tool Combo", "Count", "Destructive", "Delete w/o Count"],
  correctionRows,
  (r) => [
    escapeHTML(r.tool_combo),
    escapeHTML(r.count),
    escapeHTML(r.destructive_count),
    escapeHTML(r.delete_without_count),
  ],
)}
${table(
  ["Metric", "Value"],
  [
    { label: "Correction-like turns", value: pipelineStats.correctionLike },
    { label: "Destructive correction turns", value: pipelineStats.destructiveCorrectionCount },
    { label: "Delete without count", value: pipelineStats.deleteWithoutCount },
    { label: "Safety warnings", value: pipelineStats.safetyWarnings },
  ],
  (r) => [escapeHTML(r.label), escapeHTML(r.value)],
)}

<h2>Latency Percentiles</h2>
${table(
  ["Group", "Count", "Avg", "P50", "P95", "P99"],
  latencyRows,
  (r) => [
    escapeHTML(r.group),
    escapeHTML(r.count),
    escapeHTML(r.avg_latency ?? "—"),
    escapeHTML(r.p50 ?? "—"),
    escapeHTML(r.p95 ?? "—"),
    escapeHTML(r.p99 ?? "—"),
  ],
)}

<h2>App Version Distribution</h2>
${table(
  ["Version", "Build", "Requests", "% of Total", "Avg Tok/Req", "P95 Latency", "Error Rate"],
  versionRows,
  (r) => [
    escapeHTML(r.app_version),
    escapeHTML(r.build_number || "—"),
    escapeHTML(r.requests),
    `${escapeHTML(String(r.pct ?? 0))}%`,
    escapeHTML(r.avg_tokens_per_request ?? "—"),
    escapeHTML(r.p95_latency ?? "—"),
    `${escapeHTML(String(r.error_rate ?? 0))}%`,
  ],
)}

<h2>Top Error Messages</h2>
${table(
  ["Error Message", "Count", "Last Seen"],
  errorMsgRows,
  (r) => [
    escapeHTML(r.error_msg),
    escapeHTML(r.cnt),
    escapeHTML(r.last_seen),
  ],
)}

<h2>Install Summary</h2>
${table(
  ["Install", "Tester", "Requests", "Total Tokens", "Last Seen"],
  summaryRows,
  (r) => [
    escapeHTML(r.install_id),
    escapeHTML(r.tester_label || "—"),
    escapeHTML(r.requests),
    escapeHTML((r.total_tokens ?? 0).toLocaleString()),
    escapeHTML(r.last_seen || "—"),
  ],
)}

<h2>Recent Food Turns</h2>
${table(
  ["Timestamp", "Turn", "Flow", "Entry", "Kind", "Terminal", "Tool Combo", "Root Tok", "Sub Tok", "Resolved", "Logged", "Source Mix", "Latency", "Outcome"],
  recentFoodTurns,
  (r) => [
    escapeHTML(r.ts),
    escapeHTML(String(r.turn_id).slice(0, 8)),
    escapeHTML(r.flow_origin || "—"),
    escapeHTML(r.entry_mode || "—"),
    escapeHTML(r.request_kind || "—"),
    escapeHTML(r.terminal_outcome || "—"),
    escapeHTML(r.tool_combo || "—"),
    escapeHTML(r.root_tokens ?? "—"),
    escapeHTML(r.submodel_tokens ?? "—"),
    escapeHTML(r.resolved_item_count ?? "—"),
    escapeHTML(r.logged_item_count ?? "—"),
    escapeHTML(r.source_mix || "—"),
    escapeHTML(r.latency_ms ?? "—"),
    escapeHTML(r.outcome || "—"),
  ],
)}

<h2>Status Breakdown</h2>
${table(["Status", "Count"], statusRows, (r) => [escapeHTML(r.status), escapeHTML(r.count)])}

<h2>Recent Requests (Raw)</h2>
${table(
  ["Timestamp", "Install", "Endpoint", "Model", "Status", "Latency (ms)", "In Tok", "Out Tok", "Kind", "Role", "Turn", "Tools", "Error"],
  requestRows,
  (r) => [
    escapeHTML(r.ts),
    escapeHTML(r.install_id),
    escapeHTML(r.endpoint),
    escapeHTML(r.model || "—"),
    r.status >= 400 ? `<span class="error">${escapeHTML(r.status)}</span>` : escapeHTML(r.status),
    escapeHTML(r.latency_ms ?? "—"),
    escapeHTML(r.input_tok ?? "—"),
    escapeHTML(r.output_tok ?? "—"),
    escapeHTML(r.request_kind || "—"),
    escapeHTML(r.request_role || "—"),
    escapeHTML((r.parent_turn_id || r.turn_id || "—").slice(0, 8)),
    escapeHTML(r.tools || "—"),
    escapeHTML(r.error_msg || "—"),
  ],
)}

<h2>Recent Client Events</h2>
${table(
  ["Timestamp", "Install", "Tester", "Event", "Version", "Metadata"],
  eventRows,
  (r) => [
    escapeHTML(r.ts),
    escapeHTML(r.install_id),
    escapeHTML(r.tester_label || "—"),
    escapeHTML(r.event_type),
    escapeHTML(r.app_version && r.build_number ? `${r.app_version} (${r.build_number})` : "—"),
    escapeHTML(r.metadata || "—"),
  ],
)}
</body>
</html>`;
}

async function handleGetRegistration(request, env) {
  const installID = getInstallID(request);
  if (!installID) {
    return json({ message: "Missing install identifier." }, 400);
  }

  const registration = await readRegistration(env.DB, installID);
  return json(makeRegistrationPayload(registration));
}

async function handleRegister(request, env) {
  const installID = getInstallID(request);
  if (!installID) {
    return json({ message: "Missing install identifier." }, 400);
  }

  const existing = await readRegistration(env.DB, installID);
  if (existing) {
    return json(makeRegistrationPayload(existing));
  }

  let body;
  try {
    body = await request.json();
  } catch {
    return json({ message: "Invalid registration payload." }, 400);
  }

  const inviteCode = normalizeInviteCode(body?.inviteCode);
  if (!inviteCode) {
    return json({ message: "Invite code is required." }, 400);
  }

  const inviteRow = await env.DB.prepare(
    `SELECT code, tester_label, redeemed_count, max_redemptions
     FROM invite_codes WHERE code = ?`
  ).bind(inviteCode).first();

  if (!canRedeemInvite(inviteRow)) {
    return json({ message: "That invite code wasn't recognized." }, 403);
  }

  const now = new Date().toISOString();
  const testerLabel = inviteRow.tester_label || null;
  await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO install_registrations (install_id, invite_code, tester_label, registered_at, last_seen_at)
       VALUES (?, ?, ?, ?, ?)`
    ).bind(installID, inviteCode, testerLabel, now, now),
    env.DB.prepare(
      `UPDATE invite_codes
       SET redeemed_count = redeemed_count + 1,
           redeemed_at = ?,
           redeemed_by_install_id = ?
       WHERE code = ?`
    ).bind(now, installID, inviteCode),
  ]);

  return json({ registered: true, testerLabel, registeredAt: now });
}

async function handleClientEvents(request, env, ctx) {
  const installID = getInstallID(request);
  if (!installID) {
    return json({ message: "Missing install identifier." }, 400);
  }

  let body;
  try {
    body = await request.json();
  } catch {
    return json({ message: "Invalid client event payload." }, 400);
  }

  const eventType = String(body?.eventType ?? "").trim().slice(0, 80);
  if (!eventType) {
    return json({ message: "eventType is required." }, 400);
  }

  const registration = await readRegistration(env.DB, installID);
  const metadata = JSON.stringify(sanitizeMetadata(body?.metadata));
  const meta = readRequestMetadata(request, registration);
  const ts = new Date().toISOString();

  ctx.waitUntil(env.DB.prepare(
    `INSERT INTO client_events (install_id, tester_label, ts, event_type, metadata, app_version, build_number, platform)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?)`
  ).bind(
    installID,
    registration?.tester_label || null,
    ts,
    eventType,
    metadata,
    meta.appVersion,
    meta.buildNumber,
    meta.platform,
  ).run());

  return json({ accepted: true }, 202);
}

async function handleChatCompletions(request, env, ctx) {
  const auth = await requireRegistration(request, env);
  if (auth.response) return auth.response;

  const startedAt = Date.now();
  let body;
  try {
    body = await request.text();
  } catch {
    return json({ message: "Invalid request body." }, 400);
  }

  let model = null;
  try {
    model = JSON.parse(body)?.model ?? null;
  } catch {
    model = null;
  }

  let upstreamResponse;
  try {
    upstreamResponse = await fetch(buildOpenRouterRequest(body, env));
  } catch (error) {
    ctx.waitUntil(writeRequestLog(env.DB, {
      installID: auth.installID,
      testerLabel: auth.registration.tester_label || null,
      endpoint: "/api/v1/chat/completions",
      model,
      latencyMs: Date.now() - startedAt,
      status: 0,
      errorMsg: String(error),
      inputTok: null,
      outputTok: null,
      tools: null,
      requestKind: auth.meta.requestKind,
      promptMode: auth.meta.promptMode,
      historyCount: auth.meta.historyCount,
      toolCountExposed: auth.meta.toolCountExposed,
      turnID: auth.meta.turnID,
      parentTurnID: auth.meta.parentTurnID,
      requestRole: auth.meta.requestRole,
      itemCount: auth.meta.itemCount,
      requestOutcome: "error",
      appVersion: auth.meta.appVersion,
      buildNumber: auth.meta.buildNumber,
      platform: auth.meta.platform,
    }));
    return json({ message: "Upstream chat request failed." }, 502);
  }

  const responseText = await upstreamResponse.text();
  const parsed = tryParseJSON(responseText);
  const toolNames = extractToolNames(parsed);

  ctx.waitUntil(writeRequestLog(env.DB, {
    installID: auth.installID,
    testerLabel: auth.registration.tester_label || null,
    endpoint: "/api/v1/chat/completions",
    model,
    latencyMs: Date.now() - startedAt,
    status: upstreamResponse.status,
    errorMsg: parsed?.error?.message ?? null,
    inputTok: parsed?.usage?.prompt_tokens ?? null,
    outputTok: parsed?.usage?.completion_tokens ?? null,
    tools: toolNames.length ? JSON.stringify(toolNames) : null,
    requestKind: auth.meta.requestKind,
    promptMode: auth.meta.promptMode,
    historyCount: auth.meta.historyCount,
    toolCountExposed: auth.meta.toolCountExposed,
    turnID: auth.meta.turnID,
    parentTurnID: auth.meta.parentTurnID,
    requestRole: auth.meta.requestRole,
    itemCount: auth.meta.itemCount,
    requestOutcome: upstreamResponse.status >= 400 ? "error" : (auth.meta.requestOutcome || "success"),
    appVersion: auth.meta.appVersion,
    buildNumber: auth.meta.buildNumber,
    platform: auth.meta.platform,
  }));

  return new Response(responseText, {
    status: upstreamResponse.status,
    headers: { "Content-Type": upstreamResponse.headers.get("Content-Type") ?? "application/json" },
  });
}


async function handleDashboard(env, url) {
  const key = url.searchParams.get("key");
  if (!key || key !== env.DASHBOARD_KEY) {
    return new Response("Unauthorized", { status: 401 });
  }

  const [requestRowsResult, eventRowsResult] = await Promise.all([
    env.DB.prepare(
      `SELECT ts, install_id, tester_label, endpoint, model, status, latency_ms, input_tok, output_tok, tools,
              error_msg, app_version, build_number, request_kind, prompt_mode, history_count, tool_count_exposed,
              turn_id, parent_turn_id, request_role, item_count, request_outcome
       FROM request_logs
       ORDER BY ts DESC
       LIMIT 5000`
    ).all(),
    env.DB.prepare(
      `SELECT ts, install_id, tester_label, event_type, app_version, build_number, metadata
       FROM client_events
       ORDER BY ts DESC
       LIMIT 5000`
    ).all(),
  ]);

  const dashboardData = buildDashboardData(requestRowsResult.results || [], eventRowsResult.results || []);
  const html = buildDashboardHTML(dashboardData);
  return new Response(html, { headers: { "Content-Type": "text/html;charset=UTF-8" } });
}

async function requireRegistration(request, env) {
  const installID = getInstallID(request);
  if (!installID) {
    return { response: json({ message: "Missing install identifier." }, 400) };
  }

  const registration = await readRegistration(env.DB, installID);
  if (!registration) {
    return { response: json({ message: "This build is not registered for beta backend access." }, 403) };
  }

  const meta = readRequestMetadata(request, registration);
  env.DB.prepare(
    `UPDATE install_registrations SET last_seen_at = ? WHERE install_id = ?`
  ).bind(new Date().toISOString(), installID).run().catch(() => {});

  return { installID, registration, meta };
}

function getInstallID(request) {
  return String(request.headers.get("X-User-ID") || "").trim().slice(0, 128);
}

function readRequestMetadata(request) {
  return {
    appVersion: String(request.headers.get("X-App-Version") || "").slice(0, 40) || null,
    buildNumber: String(request.headers.get("X-Build-Number") || "").slice(0, 40) || null,
    platform: String(request.headers.get("X-Platform") || "").slice(0, 40) || null,
    requestKind: String(request.headers.get("X-Request-Kind") || "").slice(0, 40) || null,
    promptMode: String(request.headers.get("X-Prompt-Mode") || "").slice(0, 20) || null,
    historyCount: parseOptionalInt(request.headers.get("X-History-Count")),
    toolCountExposed: parseOptionalInt(request.headers.get("X-Tool-Count-Exposed")),
    turnID: String(request.headers.get("X-Turn-ID") || "").slice(0, 128) || null,
    parentTurnID: String(request.headers.get("X-Parent-Turn-ID") || "").slice(0, 128) || null,
    requestRole: String(request.headers.get("X-Request-Role") || "").slice(0, 20) || null,
    itemCount: parseOptionalInt(request.headers.get("X-Item-Count")),
    requestOutcome: String(request.headers.get("X-Request-Outcome") || "").slice(0, 40) || null,
  };
}

async function readRegistration(db, installID) {
  return db.prepare(
    `SELECT install_id, invite_code, tester_label, registered_at, last_seen_at
     FROM install_registrations WHERE install_id = ?`
  ).bind(installID).first();
}

function makeRegistrationPayload(registration) {
  if (!registration) {
    return { registered: false, testerLabel: null, registeredAt: null };
  }
  return {
    registered: true,
    testerLabel: registration.tester_label || null,
    registeredAt: registration.registered_at || null,
  };
}

function tryParseJSON(text) {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function extractToolNames(parsed) {
  const toolCalls = parsed?.choices?.[0]?.message?.tool_calls;
  if (!Array.isArray(toolCalls)) return [];
  return toolCalls
    .map((call) => call?.function?.name)
    .filter(Boolean)
    .slice(0, 20);
}

async function writeRequestLog(db, row) {
  await db.prepare(
    `INSERT INTO request_logs (
      install_id, tester_label, ts, endpoint, model, input_tok, output_tok, latency_ms,
      status, error_msg, tools, request_kind, prompt_mode, history_count, tool_count_exposed,
      turn_id, parent_turn_id, request_role, item_count, request_outcome, app_version, build_number, platform
    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
  ).bind(
    row.installID,
    row.testerLabel,
    new Date().toISOString(),
    row.endpoint,
    row.model,
    row.inputTok,
    row.outputTok,
    row.latencyMs,
    row.status,
    row.errorMsg,
    row.tools,
    row.requestKind,
    row.promptMode,
    row.historyCount,
    row.toolCountExposed,
    row.turnID,
    row.parentTurnID,
    row.requestRole,
    row.itemCount,
    row.requestOutcome,
    row.appVersion,
    row.buildNumber,
    row.platform,
  ).run();
}

function parseOptionalInt(value) {
  if (value == null || value === "") return null;
  const parsed = parseInt(value, 10);
  return Number.isFinite(parsed) ? parsed : null;
}

function json(payload, status = 200) {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}
