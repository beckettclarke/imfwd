#!/bin/bash
# Builds a throwaway chat.db that mirrors the Ventura+ schema, then runs the
# real reader against it. Useful when developing without Full Disk Access.
set -euo pipefail

DIR="${1:-/tmp/imforward-fixture}"
rm -rf "$DIR"
mkdir -p "$DIR"

cat > "$DIR/blob.swift" <<'SWIFT'
import Foundation
let data = try NSKeyedArchiver.archivedData(
    withRootObject: NSAttributedString(string: "attributed body message"),
    requiringSecureCoding: false
)
print(data.map { String(format: "%02x", $0) }.joined())
SWIFT
BLOB=$(swift "$DIR/blob.swift")

sqlite3 "$DIR/chat.db" <<SQL
create table chat (ROWID integer primary key autoincrement, chat_identifier text, display_name text, service_name text);
create table handle (ROWID integer primary key autoincrement, id text, service text);
create table message (ROWID integer primary key autoincrement, guid text, text text, attributedBody blob, handle_id integer, date integer, is_from_me integer, item_type integer, group_title text);
create table chat_message_join (chat_id integer, message_id integer);

insert into chat values (1, 'iMessage;-;+15551234567', 'Alice', 'iMessage');
insert into chat values (2, 'iMessage;-;chat-abc', 'Trip Planning', 'iMessage');
insert into handle values (1, '+15551234567', 'iMessage');

insert into message (guid, text, attributedBody, handle_id, date, is_from_me, item_type)
  values ('g1', 'hello from alice', NULL, 1, 630000000000000000, 0, 0);
insert into message (guid, text, attributedBody, handle_id, date, is_from_me, item_type)
  values ('g2', 'reply from me', NULL, 0, 640000000000000000, 1, 0);
insert into message (guid, text, attributedBody, handle_id, date, is_from_me, item_type)
  values ('g3', NULL, X'$BLOB', 1, 650000000000000000, 0, 0);

insert into chat_message_join values (1, 1);
insert into chat_message_join values (1, 2);
insert into chat_message_join values (1, 3);
insert into chat_message_join values (2, 1);
SQL

echo "fixture at $DIR/chat.db"
