// Run with: node --test supabase/functions/horme/tools.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { handleMcp } from "./tools.ts";
import type { RecordStore } from "./tools.ts";
import { decodeValue, encodeValue, materialize } from "./records.ts";
import type { SyncRecord } from "./records.ts";

function memoryStore(initial: SyncRecord[] = []): RecordStore & { records: SyncRecord[] } {
  const records = structuredClone(initial);
  return {
    records,
    async load() { return structuredClone(records); },
    async merge(changes) {
      for (const change of changes) {
        const current = records.find((r) => r.id === change.id);
        if (!current) { records.push(structuredClone(change)); continue; }
        for (const [key, field] of Object.entries(change.fields)) {
          const old = current.fields[key];
          if (!old || field.stamp.tick > old.stamp.tick || (field.stamp.tick === old.stamp.tick && field.stamp.device > old.stamp.device)) {
            current.fields[key] = field;
          }
        }
      }
    },
  };
}

const call = (store: RecordStore, name: string, args: object, now = new Date("2026-10-31T01:00:00Z")) =>
  handleMcp({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name, arguments: args } }, store, now);
const payload = (reply: any) => JSON.parse(reply.result.content[0].text);

// A record exactly as the Swift app writes it (JSONEncoder: Data as base64, values as JSON fragments).
const appTask: SyncRecord = {
  version: 1, id: "task_11111111-1111-1111-1111-111111111111",
  fields: Object.fromEntries(Object.entries({
    alive: true, id: "11111111-1111-1111-1111-111111111111", title: "電話", plannedAt: "2026-10-31T03:00:00Z",
    scheduledTime: "10:00-10:30", isMust: false, effort: "light", project: "仕事", memo: "", handoff: "番号を調べて",
    resumeNote: "", createdAt: "2026-10-30T00:00:00Z", notify: true,
    "step.22222222-2222-2222-2222-222222222222.alive": true, "step.22222222-2222-2222-2222-222222222222.title": "番号を探す",
    "step.22222222-2222-2222-2222-222222222222.isDone": false, "step.22222222-2222-2222-2222-222222222222.rank": 0,
  }).map(([k, v]) => [k, { value: encodeValue(v), stamp: { tick: 1000, device: "PHONE" } }])),
};
const appRoutine: SyncRecord = {
  version: 1, id: "routine_33333333-3333-3333-3333-333333333333",
  fields: Object.fromEntries(Object.entries({
    alive: true, id: "33333333-3333-3333-3333-333333333333", title: "金フレ", project: "TOEIC", memo: "",
    weekdays: [2, 3, 4, 5, 6, 7], time: "19:00-20:30", notify: true, isBlock: false, isPaused: false,
    createdAt: "2026-10-01T00:00:00Z", "move.2026-10-30": { toDay: "2026-10-31", time: "21:00-22:30" },
  }).map(([k, v]) => [k, { value: encodeValue(v), stamp: { tick: 1000, device: "PHONE" } }])),
};

test("values round-trip as base64 JSON, including Japanese", () => {
  assert.equal(decodeValue(encodeValue("やり方")), "やり方");
  assert.equal(encodeValue(true), "dHJ1ZQ==");
});

test("today lists tasks and routines in time order, with the moved routine day", async () => {
  const store = memoryStore([appTask, appRoutine]);
  const today = payload(await call(store, "get_today", {}));
  assert.equal(today.date, "2026-10-31");
  assert.deepEqual(today.items.map((i: any) => [i.title, i.time]), [
    ["電話", "10:00-10:30"], ["金フレ", "19:00-20:30"], ["金フレ", "21:00-22:30"],
  ]);
  assert.equal(today.items[0].nextStep, "番号を探す");
  assert.equal(today.items[0].handoff, "番号を調べて");
  assert.equal(today.items[2].originalDay, "2026-10-30");
});

test("edits touch only their fields and keep the app's other changes", async () => {
  const store = memoryStore([appTask]);
  await call(store, "update_task", { id: appTask.id.slice(5).toLowerCase(), memo: "調べて番号を書いた", handoff: "" });
  // Meanwhile the app renamed the task with an older stamp than Claude's but a different field.
  await store.merge([{ version: 1, id: appTask.id, fields: { title: { value: encodeValue("歯医者に電話"), stamp: { tick: 1001, device: "PAD" } } } }]);
  const task = materialize(store.records).tasks[0];
  assert.equal(task.title, "歯医者に電話");
  assert.equal(task.memo, "調べて番号を書いた");
  assert.equal(task.handoff, "");
  assert.equal(store.records[0].fields.memo.stamp.device, "claude");
  assert.ok(store.records[0].fields.memo.stamp.tick > 1001);
});

test("adding, completing and removing tasks", async () => {
  const store = memoryStore([appTask]);
  const added = payload(await call(store, "add_tasks", { tasks: [
    { title: "資料を読む", date: "2026-11-02", time: "9:00", project: "TOEIC" },
    { title: "いつか", date: "anytime" },
  ] })).added;
  assert.equal(added.length, 2);
  assert.match(added[0], /^[0-9A-F-]{36}$/);
  const book = materialize(store.records);
  const read = book.tasks.find((t) => t.title === "資料を読む")!;
  assert.equal(read.plannedAt, "2026-11-02T03:00:00Z");
  assert.equal(read.scheduledTime, "9:00");
  assert.equal(book.tasks.find((t) => t.title === "いつか")!.plannedAt, undefined);
  await call(store, "set_done", { ids: [added[0]], done: true });
  assert.match(materialize(store.records).tasks.find((t) => t.id === added[0])!.completedAt!, /^2026-10-31T01:00:00Z$/);
  await call(store, "remove_tasks", { ids: [added[1]] });
  assert.equal(materialize(store.records).tasks.some((t) => t.id === added[1]), false);
});

test("invalid input is refused with a readable message", async () => {
  const reply: any = await call(memoryStore(), "add_tasks", { tasks: [{ title: "x", date: "11/2" }] });
  assert.equal(reply.result.isError, true);
  assert.match(reply.result.content[0].text, /YYYY-MM-DD/);
});

test("routine days, board cards and ideas", async () => {
  const store = memoryStore([appRoutine]);
  await call(store, "check_routine", { id: appRoutine.id.slice(8), date: "2026-10-30", done: true });
  assert.deepEqual(materialize(store.records).routines[0].doneDays, ["2026-10-30"]);
  await call(store, "check_routine", { id: appRoutine.id.slice(8), date: "2026-10-30", done: false });
  assert.deepEqual(materialize(store.records).routines[0].doneDays, []);
  // One day off: moved to no day, so that day shows nothing; and back again.
  const before = payload(await call(store, "get_days", { start: "2026-11-03" }));
  assert.ok(JSON.stringify(before).includes(appRoutine.id.slice(8)));
  await call(store, "skip_routine", { id: appRoutine.id.slice(8), dates: ["2026-11-03"] });
  assert.deepEqual(materialize(store.records).routines[0].moves["2026-11-03"], { toDay: "", time: "" });
  const skipped = payload(await call(store, "get_days", { start: "2026-11-03" }));
  assert.ok(!JSON.stringify(skipped).includes(appRoutine.id.slice(8)));
  await call(store, "skip_routine", { id: appRoutine.id.slice(8), dates: ["2026-11-03"], skip: false });
  assert.equal(materialize(store.records).routines[0].moves["2026-11-03"], undefined);
  // A day with a 休日 event is a day off for a routine that rests on it.
  // Some clients send the list as text.
  await call(store, "update_routine", { id: appRoutine.id.slice(8), rest_on_events: '["休日", "休暇"]' });
  assert.deepEqual(materialize(store.records).routines[0].restOnEvents, ["休日", "休暇"]);
  await call(store, "update_routine", { id: appRoutine.id.slice(8), rest_on_events: ["休日", "休暇"] });
  await call(store, "add_tasks", { tasks: [{ title: "冬季休暇", date: "2026-11-04", kind: "event" }] });
  const off = payload(await call(store, "get_days", { start: "2026-11-04" }));
  assert.ok(!JSON.stringify(off).includes(appRoutine.id.slice(8)));
  const on = payload(await call(store, "get_days", { start: "2026-11-05" }));
  assert.ok(JSON.stringify(on).includes(appRoutine.id.slice(8)));
  const card = payload(await call(store, "set_board_card", { title: "TOEIC対策", detail: "1. 単語" })).added;
  await call(store, "set_board_card", { id: card, goal: "650点" });
  const board = payload(await call(store, "get_board", {}));
  assert.equal(board[0].goal, "650点");
  assert.equal(board[0].detail, "1. 単語");
  await call(store, "add_idea", { text: "散歩中に単語" });
  assert.equal(materialize(store.records).ideas[0].text, "散歩中に単語");
});

test("protocol: initialize, list, notifications and unknown methods", async () => {
  const store = memoryStore();
  const init: any = await handleMcp({ jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "2025-06-18" } }, store);
  assert.equal(init.result.serverInfo.name, "horme");
  const list: any = await handleMcp({ jsonrpc: "2.0", id: 2, method: "tools/list" }, store);
  assert.ok(list.result.tools.some((t: any) => t.name === "get_today"));
  assert.equal(await handleMcp({ jsonrpc: "2.0", method: "notifications/initialized" }, store), null);
  const unknown: any = await handleMcp({ jsonrpc: "2.0", id: 3, method: "nope" }, store);
  assert.equal(unknown.error.code, -32601);
});

test("events are scheduled but never to-dos", async () => {
  const store = memoryStore();
  const added = payload(await call(store, "add_tasks", { tasks: [
    { title: "友達に会う", date: "2026-10-31", time: "18:00-21:00", kind: "event", must: true, deadline: "2026-10-31" },
  ] })).added;
  const event = materialize(store.records).tasks[0];
  assert.equal(event.isEvent, true);
  assert.equal(event.isMust, false);
  assert.equal(event.deadline, undefined);
  const today = payload(await call(store, "get_today", {}));
  assert.equal(today.items[0].kind, "event");
  assert.equal(today.required.length, 0);
  assert.equal(today.musts.length, 0, "an event is never ★");
  await call(store, "set_done", { ids: added, done: true });
  assert.ok(materialize(store.records).tasks[0].completedAt, "an event can be marked as happened");
  const undated: any = await call(store, "add_tasks", { tasks: [{ title: "いつか会う", date: "anytime", kind: "event" }] });
  assert.equal(undated.result.isError, true);
  const plain = payload(await call(store, "add_tasks", { tasks: [{ title: "買い物", date: "2026-10-31", must: true }] })).added[0];
  await call(store, "update_task", { id: plain, kind: "event" });
  const changed = materialize(store.records).tasks.find((t) => t.id === plain)!;
  assert.equal(changed.isEvent, true);
  assert.equal(changed.isMust, false);
  const anytime = payload(await call(store, "add_tasks", { tasks: [{ title: "本を読む", date: "anytime" }] })).added[0];
  const refused: any = await call(store, "update_task", { id: anytime, kind: "event" });
  assert.equal(refused.result.isError, true);
});

test("pieces: the first takes the parent's day, the parent finishes with the last, and removing the parent takes them all", async () => {
  const store = memoryStore();
  const add = await call(store, "add_tasks", { tasks: [{ title: "提案書", date: "2026-10-31", time: "14:00-15:00", must: true }] });
  const parent = JSON.parse(add.result.content[0].text).added[0];
  const pieces = await call(store, "add_tasks", { tasks: [{ title: "見出し", parent }, { title: "本文", parent }] });
  const [first, second] = JSON.parse(pieces.result.content[0].text).added;
  let book = materialize(store.records);
  const top = book.tasks.find((t) => t.id === parent)!;
  assert.equal(top.plannedAt ?? null, null);
  assert.equal(top.isMust, true);
  const head = book.tasks.find((t) => t.id === first)!;
  assert.equal(head.plannedAt, "2026-10-31T03:00:00Z");
  assert.equal(head.scheduledTime, "14:00-15:00");
  assert.equal(book.tasks.find((t) => t.id === second)!.plannedAt ?? null, null);

  const read = await call(store, "get_task", { id: parent });
  assert.deepEqual(JSON.parse(read.result.content[0].text).pieces.map((p: any) => p.title), ["見出し", "本文"]);

  await call(store, "set_done", { ids: [first], done: true });
  assert.equal(materialize(store.records).tasks.find((t) => t.id === parent)!.completedAt ?? null, null);
  await call(store, "set_done", { ids: [second], done: true });
  assert.ok(materialize(store.records).tasks.find((t) => t.id === parent)!.completedAt);
  await call(store, "set_done", { ids: [second], done: false });
  assert.equal(materialize(store.records).tasks.find((t) => t.id === parent)!.completedAt ?? null, null);

  const dated = await call(store, "update_task", { id: parent, date: "2026-11-01" });
  assert.equal(dated.result.isError, true);

  await call(store, "remove_tasks", { ids: [parent] });
  book = materialize(store.records);
  assert.equal(book.tasks.length, 0);
});

test("★ alone never makes a task due today; it is listed with the musts until its deadline", async () => {
  const store = memoryStore();
  // `call` reads on 2026-10-31.
  await call(store, "add_tasks", { tasks: [
    { title: "申請書", date: "anytime", must: true, deadline: "2026-11-20" },
    { title: "更新", date: "anytime", must: true },
    { title: "支払い", date: "anytime", deadline: "2026-10-31" },
  ] });
  const read = payload(await call(store, "get_today", {}));
  assert.deepEqual(read.required.map((t: any) => t.title), ["支払い"]);
  assert.deepEqual(read.musts.map((t: any) => t.title), ["申請書", "更新"], "nearest deadline first, undated last");
});

test("routines: Claude can make one when asked, change it and pause it", async () => {
  const store = memoryStore();
  const id = payload(await call(store, "add_routine", { title: "英単語", time: "7:30-7:45", weekdays: [2, 3, 4, 5, 6], project: "TOEIC" })).added;
  let routine = materialize(store.records).routines.find((r) => r.id === id)!;
  assert.deepEqual(routine.weekdays, [2, 3, 4, 5, 6]);
  assert.equal(routine.time, "7:30-7:45");
  assert.equal(routine.isBlock, false);
  assert.equal(routine.notify, true);
  await call(store, "update_routine", { id, time: "8:00-8:15", paused: true });
  routine = materialize(store.records).routines.find((r) => r.id === id)!;
  assert.equal(routine.time, "8:00-8:15");
  assert.equal(routine.isPaused, true);
  const held = payload(await call(store, "add_routine", { title: "睡眠", time: "0:00-7:00", held: true })).added;
  const sleep = materialize(store.records).routines.find((r) => r.id === held)!;
  assert.deepEqual([sleep.isBlock, sleep.notify, sleep.weekdays.length], [true, false, 7]);
  const bad: any = await call(store, "add_routine", { title: "x", weekdays: [8] });
  assert.equal(bad.result.isError, true);
});

test("projects: read goal and checkpoints, make and change them, rename carries the tasks along", async () => {
  const store = memoryStore();
  const id = payload(await call(store, "set_project", { name: "TOEIC", goal: "本番で500点", deadline: "2026-12-20" })).added;
  await call(store, "add_tasks", { tasks: [{ title: "模試を解く", project: "TOEIC", date: "anytime" }] });
  const m1 = payload(await call(store, "set_milestone", { project: id, title: "単語帳を1周" })).added;
  const m2 = payload(await call(store, "set_milestone", { project: id, title: "模試", kind: "number", target: 450, current: 420, unit: "点" })).added;
  await call(store, "set_milestone", { project: id, milestone: m1, done: true });
  let read = payload(await call(store, "get_projects", {}));
  assert.equal(read[0].goal, "本番で500点");
  assert.equal(read[0].deadline, "2026-12-20");
  assert.deepEqual(read[0].milestones.map((m: any) => [m.title, m.done]), [["単語帳を1周", true], ["模試", false]]);
  assert.equal(read[0].milestones[1].current, 420);
  assert.deepEqual(read[0].openTasks.map((t: any) => t.title), ["模試を解く"]);
  await call(store, "set_project", { id, name: "英語" });
  const book = materialize(store.records);
  assert.equal(book.tasks[0].project, "英語");
  await call(store, "set_milestone", { project: id, milestone: m2, remove: true });
  read = payload(await call(store, "get_projects", {}));
  assert.deepEqual(read[0].milestones.map((m: any) => m.title), ["単語帳を1周"]);
  const dup: any = await call(store, "set_project", { name: "英語" });
  assert.equal(dup.result.isError, true);
});

test("lists: add things, plan one, check off a trip, and the app's fields are written", async () => {
  const store = memoryStore([]);
  const now = new Date("2026-11-11T01:00:00Z");
  const first = payload(await call(store, "add_list_items", {
    new_list: "スーパー", items: [{ title: "卵", group: "乳製品・卵" }, { title: "牛乳", memo: "低脂肪", group: "乳製品・卵" }],
  }, now));
  assert.equal(first.createdList, true);
  const again = payload(await call(store, "add_list_items", { new_list: "スーパー", items: [{ title: "パン" }] }, now));
  assert.equal(again.list, first.list, "a list with the same name is reused");
  assert.equal(again.createdList, undefined);

  const trip = payload(await call(store, "add_tasks", { tasks: [{ title: "買い物", date: "2026-11-11", from_list: first.list }] }, now));
  const lists = payload(await call(store, "get_lists", {}, now)).lists;
  assert.equal(lists[0].open.length, 3);
  assert.equal(lists[0].open.filter((i: any) => i.group === "乳製品・卵").length, 2);
  assert.deepEqual([lists[0].trip.done, lists[0].trip.total], [0, 3]);

  const later = new Date("2026-11-11T08:00:00Z");
  await call(store, "check_list_items", { ids: [...first.added, ...again.added], done: true }, later);
  const book = materialize(store.records);
  assert.ok(book.tasks.find((t) => t.id === trip.added[0])!.completedAt, "checking off everything finishes the trip");
  assert.equal(book.items.filter((i) => i.doneAt).length, 3);
  const history = payload(await call(store, "get_lists", { list: first.list }, later)).lists[0];
  assert.equal(history.doneCount, 3);
  assert.equal(history.done.length, 3);

  // Putting the last one back reopens the trip it finished.
  await call(store, "check_list_items", { ids: [again.added[0]], done: false }, new Date("2026-11-11T09:00:00Z"));
  assert.equal(materialize(store.records).tasks.find((t) => t.id === trip.added[0])!.completedAt, null);

  // Records carry exactly what the Swift ListItem decoder needs.
  const record = store.records.find((r) => r.id === `item_${first.added[1]}`)!;
  for (const key of ["id", "listID", "title", "memo", "link", "place", "createdAt"]) assert.ok(record.fields[key], key);
  assert.equal(decodeValue(record.fields.memo.value), "低脂肪");
});

test("lists: a plan made from a thing takes it into the history when done, and back when undone", async () => {
  const store = memoryStore([]);
  const now = new Date("2026-11-11T01:00:00Z");
  const added = payload(await call(store, "add_list_items", {
    new_list: "行きたいところ", items: [{ title: "美術館", place: "上野公園", link: "https://example.com" }],
  }, now));
  const plan = payload(await call(store, "add_tasks", {
    tasks: [{ title: "美術館に行く", kind: "event", date: "2026-11-14", time: "10:00-12:00", from_item: added.added[0] }],
  }, now));
  const listed = payload(await call(store, "get_lists", {}, now)).lists[0];
  assert.equal(listed.open[0].plan.id, plan.added[0]);
  assert.equal(listed.open[0].place, "上野公園");
  const days = payload(await call(store, "get_days", { start: "2026-11-14", days: 1 }, now));
  assert.equal(days[0].items[0].fromItem.title, "美術館");

  await call(store, "set_done", { ids: plan.added, done: true }, new Date("2026-11-14T05:00:00Z"));
  assert.ok(materialize(store.records).items[0].doneAt);
  await call(store, "set_done", { ids: plan.added, done: false }, new Date("2026-11-14T06:00:00Z"));
  assert.equal(materialize(store.records).items[0].doneAt, null);

  await call(store, "update_list_item", { id: added.added[0], memo: "常設展だけでいい" }, now);
  assert.equal(materialize(store.records).items[0].memo, "常設展だけでいい");
  await call(store, "update_list_item", { id: added.added[0], remove: true }, now);
  assert.equal(materialize(store.records).items.length, 0);
});

test("a task without its own deadline is due on its project's", async () => {
  const store = memoryStore([]);
  const now = new Date("2026-11-11T01:00:00Z");
  const project = payload(await call(store, "set_project", { name: "来客準備", deadline: "2026-11-21" }, now));
  await call(store, "add_tasks", { tasks: [{ title: "居間を片付ける", date: "anytime", project: "来客準備" },
    { title: "布団を干す", date: "anytime", project: "来客準備", deadline: "2026-11-25" }] }, now);
  assert.equal(payload(await call(store, "get_today", {}, now)).required.length, 0);
  const due = payload(await call(store, "get_today", {}, new Date("2026-11-21T01:00:00Z"))).required;
  assert.deepEqual(due.map((t: any) => [t.title, t.deadline, t.projectDeadline]), [["居間を片付ける", "2026-11-21", true]]);
  assert.ok(project.added);
});

test("lists: things carry several notes and named links; notes can be added after a thing is done", async () => {
  const store = memoryStore();
  const now = new Date("2026-11-14T01:00:00Z");
  const added = payload(await call(store, "add_list_items", {
    new_list: "旧裏カード保存研究",
    items: [{
      title: "スリーブの比較", notes: ["目的：退色を防ぐ", "手順：3種類で1か月"],
      links: [{ url: "https://example.com/paper", title: "参考資料" }, { url: "https://claude.ai/chat/1" }],
    }, { title: "旧形式", memo: "メモ1つ", link: "https://example.com/old" }],
  }, now));
  const [id, oldStyle] = added.added;
  const record = store.records.find((r) => r.id === `item_${id}`)!;
  assert.equal(decodeValue(record.fields.memo.value), "目的：退色を防ぐ\n\n手順：3種類で1か月", "older apps read every note");
  assert.equal(decodeValue(record.fields.link.value), "https://example.com/paper", "and the first link");
  let list = payload(await call(store, "get_lists", {}, now)).lists[0];
  const item = list.open.find((i: any) => i.id === id);
  assert.deepEqual(item.notes.map((n: any) => n.text), ["目的：退色を防ぐ", "手順：3種類で1か月"]);
  assert.deepEqual(item.links.map((l: any) => [l.title, l.url]), [["参考資料", "https://example.com/paper"], [undefined, "https://claude.ai/chat/1"]]);
  assert.deepEqual(list.open.find((i: any) => i.id === oldStyle).notes.map((n: any) => n.text), ["メモ1つ"]);
  assert.equal(list.updated, "2026-11-14");

  // Done, then how it went is added on a later day.
  const later = new Date("2026-12-20T03:00:00Z");
  await call(store, "check_list_items", { ids: [id], done: true }, later);
  const update = payload(await call(store, "update_list_item", {
    id, add_notes: ["結果：差はなかった"], add_links: [{ url: "https://example.com/result", title: "結果の写真" }],
  }, later));
  assert.deepEqual([update.notes, update.links], [3, 3]);
  const history = payload(await call(store, "get_lists", { list: list.id }, later)).lists[0];
  assert.equal(history.updated, "2026-12-20");
  const done = history.done.find((i: any) => i.id === id);
  assert.deepEqual(done.notes.map((n: any) => [n.text, n.day]).at(-1), ["結果：差はなかった", "2026-12-20"]);

  // Replacing keeps the notes named by id, with their day, and drops the rest.
  const first = done.notes[0];
  await call(store, "update_list_item", { id, notes: [{ id: first.id, text: "目的：退色と反りを防ぐ" }, { text: "補足" }] }, later);
  const book = materialize(store.records);
  const saved = book.items.find((i) => i.id === id)!;
  assert.deepEqual(saved.notes!.map((n) => n.text), ["目的：退色と反りを防ぐ", "補足"]);
  assert.equal(saved.notes![0].createdAt, "2026-11-14T01:00:00Z");

  // A thing saved with one memo and link is changed through them as the first of each.
  await call(store, "update_list_item", { id: oldStyle, add_notes: ["2つ目"] }, later);
  list = payload(await call(store, "get_lists", {}, later)).lists[0];
  assert.deepEqual(list.open.find((i: any) => i.id === oldStyle).notes.map((n: any) => n.text), ["メモ1つ", "2つ目"]);

  // Removing a thing still counts as a change to the list.
  const end = new Date("2027-01-05T03:00:00Z");
  await call(store, "update_list_item", { id: oldStyle, remove: true }, end);
  assert.equal(payload(await call(store, "get_lists", {}, end)).lists[0].updated, "2027-01-05");
});

test("a plan made from a thing shows its notes and links rather than copying them", async () => {
  const store = memoryStore();
  const now = new Date("2026-11-14T01:00:00Z");
  const added = payload(await call(store, "add_list_items", {
    new_list: "問い合わせ", items: [{ title: "保管業者", notes: ["見積もりを頼む"], links: [{ url: "https://example.com/contact", title: "問い合わせ先" }] }],
  }, now));
  const plan = payload(await call(store, "add_tasks", { tasks: [{ title: "保管業者に電話", from_item: added.added[0] }] }, now));
  const task = payload(await call(store, "get_task", { id: plan.added[0] }, now));
  assert.equal(task.memo, undefined);
  assert.deepEqual(task.fromItem.notes.map((n: any) => n.text), ["見積もりを頼む"]);
  assert.equal(task.fromItem.links[0].title, "問い合わせ先");
});

test("ideas take several notes, and more can be added later", async () => {
  const store = memoryStore();
  const now = new Date("2026-11-14T01:00:00Z");
  const idea = payload(await call(store, "add_idea", { text: "カセット構想", notes: ["外のアプリを起動", "機能パック"] }, now));
  await call(store, "add_idea_notes", { id: idea.added, notes: ["仕上げのあとで相談"] }, new Date("2026-11-15T01:00:00Z"));
  const ideas = payload(await call(store, "get_ideas", {}, now)).ideas;
  assert.deepEqual(ideas[0].notes.map((n: any) => [n.text, n.day]), [
    ["外のアプリを起動", "2026-11-14"], ["機能パック", "2026-11-14"], ["仕上げのあとで相談", "2026-11-15"],
  ]);
  const record = store.records.find((r) => r.id === `idea_${idea.added}`)!;
  const notes = decodeValue(record.fields.notes.value) as any[];
  for (const note of notes) for (const key of ["id", "text", "createdAt"]) assert.ok(note[key], key);
});

test("つながり: a next task is added after one, shown as its next, and kept whole when one is removed", async () => {
  const store = memoryStore();
  const now = new Date("2026-11-17T01:00:00Z");
  const first = payload(await call(store, "add_tasks", { tasks: [{ title: "解約の申込みをする", project: "引っ越し" }] }, now)).added[0];
  const next = payload(await call(store, "add_tasks", { tasks: [{ title: "保証金の返還を確認する", after: first }] }, now)).added[0];
  const before = payload(await call(store, "add_tasks", { tasks: [{ title: "連絡先を調べる", before: first }] }, now)).added[0];
  let task = payload(await call(store, "get_task", { id: next }, now));
  assert.deepEqual([task.after.title, task.after.done, task.project], ["解約の申込みをする", false, "引っ越し"]);
  assert.equal(payload(await call(store, "get_task", { id: before }, now)).next.title, "解約の申込みをする");
  assert.equal(payload(await call(store, "get_task", { id: first }, now)).after.title, "連絡先を調べる");

  await call(store, "remove_tasks", { ids: [first] }, now);
  task = payload(await call(store, "get_task", { id: next }, now));
  assert.equal(task.after.title, "連絡先を調べる", "the ones around a removed task join up");

  await call(store, "update_task", { id: next, unlink: true }, now);
  assert.equal(payload(await call(store, "get_task", { id: next }, now)).after, undefined);
  assert.equal(payload(await call(store, "get_task", { id: before }, now)).next, undefined);
  const record = store.records.find((r) => r.id === `task_${next}`)!;
  assert.equal(decodeValue(record.fields.follows.value), null, "the link is cleared, not left behind");
});

test("期間タスク: made with period_from and deadline, listed on the days of its stretch, and taken off again", async () => {
  const store = memoryStore();
  const now = new Date("2026-11-17T01:00:00Z");
  const id = payload(await call(store, "add_tasks", {
    tasks: [{ title: "12月中にアポ", date: "anytime", period_from: "2026-12-01", deadline: "2026-12-31" }],
  }, now)).added[0];
  assert.deepEqual(payload(await call(store, "get_task", { id }, now)).period, { from: "2026-12-01", to: "2026-12-31" });
  assert.deepEqual(payload(await call(store, "get_today", {}, now)).periods, [], "not before its first day");
  const inDecember = payload(await call(store, "get_today", {}, new Date("2026-12-05T01:00:00Z"))).periods;
  assert.deepEqual(inDecember.map((t: any) => t.title), ["12月中にアポ"]);

  const bad = await call(store, "add_tasks", { tasks: [{ title: "終わりがない", period_from: "2026-12-01" }] }, now);
  assert.equal(bad.result.isError, true, "a stretch needs its last day");

  await call(store, "update_task", { id, period_from: "" }, now);
  const task = payload(await call(store, "get_task", { id }, now));
  assert.equal(task.period, undefined);
  assert.equal(task.deadline, "2026-12-31", "the deadline stays");
  await call(store, "update_task", { id, period_from: "2026-12-10" }, now);
  await call(store, "update_task", { id, deadline: "" }, now);
  assert.equal(payload(await call(store, "get_task", { id }, now)).period, undefined, "no deadline, no stretch");
  const record = store.records.find((r) => r.id === `task_${id}`)!;
  assert.equal(decodeValue(record.fields.periodStart.value), null);
});

test("a new list goes on top; ideas are bundled under a label and taken out again", async () => {
  const store = memoryStore();
  const now = new Date("2026-11-18T01:00:00Z");
  await call(store, "add_list_items", { new_list: "行きたいところ", items: [{ title: "上野" }] }, now);
  await call(store, "add_list_items", { new_list: "読みたい本", items: [{ title: "百年の孤独" }] }, new Date("2026-11-18T02:00:00Z"));
  assert.deepEqual(payload(await call(store, "get_lists", {}, now)).lists.map((l: any) => l.name), ["読みたい本", "行きたいところ"]);

  const a = payload(await call(store, "add_idea", { text: "机を窓際に" }, now)).added;
  const b = payload(await call(store, "add_idea", { text: "照明を替える" }, now)).added;
  await call(store, "bundle_ideas", { ids: [a, b], label: " 部屋 " }, now);
  const c = payload(await call(store, "add_idea", { text: "観葉植物", bundle: "部屋" }, now)).added;
  let ideas = payload(await call(store, "get_ideas", {}, now)).ideas;
  assert.deepEqual(ideas.filter((i: any) => i.bundle === "部屋").map((i: any) => i.id).sort(), [a, b, c].sort());
  await call(store, "bundle_ideas", { ids: [b], label: "" }, now);
  ideas = payload(await call(store, "get_ideas", {}, now)).ideas;
  assert.equal(ideas.find((i: any) => i.id === b).bundle, undefined, "taken out of the bundle");
});

test("パッケージ: saved, put into a task as pieces and into an event as 関連タスク due on its day", async () => {
  const store = memoryStore();
  const now = new Date("2026-11-18T01:00:00Z");
  await call(store, "save_package", { name: "旅行の準備", items: ["荷造り", " ", "レンタカーを手配"] }, now);
  assert.deepEqual(payload(await call(store, "get_packages", {}, now)).map((p: any) => p.items), [["荷造り", "レンタカーを手配"]]);
  const trip = payload(await call(store, "add_tasks", { tasks: [{ title: "京都旅行", kind: "event", date: "2026-11-30" }] }, now)).added[0];
  await call(store, "apply_package", { package: "旅行の準備", to: trip }, now);
  const own = payload(await call(store, "add_tasks", { tasks: [{ title: "宿の確認メール", event: trip }] }, now)).added[0];
  const task = payload(await call(store, "get_task", { id: own }, now));
  assert.deepEqual([task.forEvent.title, task.deadline], ["京都旅行", "2026-11-30"]);
  assert.deepEqual(payload(await call(store, "get_task", { id: trip }, now)).related, { done: 0, total: 3 });

  const parent = payload(await call(store, "add_tasks", { tasks: [{ title: "旅行の準備（札幌）", date: "2026-12-10" }] }, now)).added[0];
  await call(store, "apply_package", { package: "旅行の準備", to: parent }, now);
  const pieces = payload(await call(store, "get_task", { id: parent }, now)).pieces;
  assert.deepEqual(pieces.map((p: any) => [p.title, p.date]), [["荷造り", "2026-12-10"], ["レンタカーを手配", "anytime"]]);

  await call(store, "remove_tasks", { ids: [trip] }, now);
  assert.equal(payload(await call(store, "get_task", { id: own }, now)).forEvent, undefined, "the task stays, on its own");
});
