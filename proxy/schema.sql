CREATE TABLE IF NOT EXISTS invite_codes (
    code                    TEXT PRIMARY KEY,
    tester_label            TEXT,
    max_redemptions         INTEGER NOT NULL DEFAULT 1,
    redeemed_count          INTEGER NOT NULL DEFAULT 0,
    redeemed_at             TEXT,
    redeemed_by_install_id  TEXT,
    created_at              TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS install_registrations (
    install_id      TEXT PRIMARY KEY,
    invite_code     TEXT NOT NULL,
    tester_label    TEXT,
    registered_at   TEXT NOT NULL,
    last_seen_at    TEXT
);

CREATE TABLE IF NOT EXISTS request_logs (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    install_id    TEXT NOT NULL,
    tester_label  TEXT,
    ts            TEXT NOT NULL,
    endpoint      TEXT NOT NULL,
    model         TEXT,
    input_tok     INTEGER,
    output_tok    INTEGER,
    latency_ms    INTEGER,
    status        INTEGER,
    error_msg     TEXT,
    tools         TEXT,
    request_kind  TEXT,
    prompt_mode   TEXT,
    history_count INTEGER,
    tool_count_exposed INTEGER,
    turn_id       TEXT,
    parent_turn_id TEXT,
    request_role  TEXT,
    item_count    INTEGER,
    request_outcome TEXT,
    app_version   TEXT,
    build_number  TEXT,
    platform      TEXT
);

CREATE TABLE IF NOT EXISTS client_events (
    id            INTEGER PRIMARY KEY AUTOINCREMENT,
    install_id    TEXT NOT NULL,
    tester_label  TEXT,
    ts            TEXT NOT NULL,
    event_type    TEXT NOT NULL,
    metadata      TEXT,
    app_version   TEXT,
    build_number  TEXT,
    platform      TEXT
);

CREATE INDEX IF NOT EXISTS idx_request_logs_install ON request_logs(install_id);
CREATE INDEX IF NOT EXISTS idx_request_logs_ts ON request_logs(ts);
CREATE INDEX IF NOT EXISTS idx_request_logs_turn ON request_logs(turn_id);
CREATE INDEX IF NOT EXISTS idx_request_logs_parent_turn ON request_logs(parent_turn_id);
CREATE INDEX IF NOT EXISTS idx_client_events_install ON client_events(install_id);
CREATE INDEX IF NOT EXISTS idx_client_events_ts ON client_events(ts);
