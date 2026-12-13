// Horme's MCP tools. Each call reads the records, writes only the fields it changes (stamped as "claude"),
// and lets the database merge them, so the app's own edits made at the same time survive.

import { addDays, agenda, dayKey, dayToISO, isAlive, itemLinks, itemNotes, lastChange, listProgress, materialize, newID, noteAndLinkFields, nowISO, piecesOf, taskItem, todayKey, Writer } from "./records.ts";
import type { Book, ItemLink, ItemNote, ListItem, Milestone, Project, StockList, SyncRecord, Task, TaskPackage } from "./records.ts";

export interface RecordStore {
  load(): Promise<SyncRecord[]>;
  merge(changes: SyncRecord[]): Promise<void>;
}

type Args = Record<string, any>;
type Tool = {
  name: string; title: string; description: string; inputSchema: Record<string, unknown>;
  run: (args: Args, ctx: { records: SyncRecord[]; book: Book; now: Date }) => { result: unknown; changes?: SyncRecord[] };
};

const REST_ON_EVENTS = {
  type: "array", items: { type: "string" },
  description: "この言葉を名前に含むイベント（例：休日、休暇）がある日は、このルーティンを休みにする。仕事のブロックに使う。空の配列で解除",
};
/** The words, from an array or (from clients that send it as text) a JSON array or a list split by 、 or commas. */
function restWords(value: unknown): string[] {
  let list: unknown = value;
  if (typeof value === "string") {
    try { list = JSON.parse(value); } catch { list = value.split(/[、,，]/); }
    if (typeof list === "string") list = [list];
  }
  return Array.isArray(list) ? list.map((w) => String(w).trim()).filter(Boolean) : [];
}
const DATE = { type: "string", description: 'YYYY-MM-DD（日本時間）。日付を決めないものは "anytime"' };
const TIME = { type: "string", description: '時間帯 "19:00-20:30"。開始だけなら "9:00"（1時間）。空文字で時間を消す' };
const IDS = { type: "array", items: { type: "string" }, minItems: 1, description: "id の配列" };

function find(book: Book, id: string): Task {
  const task = book.tasks.find((t) => t.id.toUpperCase() === String(id).toUpperCase());
  if (!task) throw new Error(`タスクが見つかりません: ${id}。先に get_today / get_days で id を確かめてください。`);
  return task;
}

function validDate(value: string) {
  if (value === "anytime") return;
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value) || Number.isNaN(Date.parse(`${value}T00:00:00Z`))) {
    throw new Error(`日付は YYYY-MM-DD か "anytime" で渡してください: ${value}`);
  }
}

function validTime(value: string) {
  if (value === "" || /^\d{1,2}:\d{2}(\s*[-–~〜]\s*\d{1,2}:\d{2})?$/.test(value.trim())) return;
  throw new Error(`時間帯は "19:00-20:30" か "9:00" の形で渡してください: ${value}`);
}

function validWeekdays(value: unknown): number[] | undefined {
  if (value === undefined || value === null) return undefined;
  if (!Array.isArray(value) || !value.length || !value.every((d) => Number.isInteger(d) && d >= 1 && d <= 7)) {
    throw new Error("weekdays は 1（日曜）〜7（土曜）の数の配列で渡してください。");
  }
  return [...new Set(value as number[])].sort();
}

function findProject(book: Book, id: string): Project {
  const project = book.projects.find((p) => p.id.toUpperCase() === String(id).toUpperCase());
  if (!project) throw new Error(`プロジェクトが見つかりません: ${id}。先に get_projects で id を確かめてください。`);
  return project;
}

/** How far a checkpoint has come, as the app counts it. */
function progress(book: Book, project: Project, m: Milestone) {
  const linked = book.tasks.filter((t: any) => sameID(t.milestoneID, m.id));
  const routines = book.routines.filter((r: any) => sameID(r.milestoneID, m.id));
  switch (m.kind) {
    case "check": return { done: m.isDone };
    case "number": return { current: m.current, target: m.target, unit: m.unit, done: m.current >= m.target };
    case "count": {
      const count = m.current + linked.filter((t) => t.completedAt).length + routines.reduce((n, r) => n + r.doneDays.length, 0);
      return { current: count, target: m.target, unit: m.unit, done: count >= m.target };
    }
    case "tasks": {
      const done = linked.filter((t) => t.completedAt).length;
      return { current: done, target: linked.length, done: linked.length > 0 && done === linked.length };
    }
  }
}

const sameKey = (a: string, b: string) => a.replace(/\s+/g, "").toLowerCase() === b.replace(/\s+/g, "").toLowerCase();

const sameID = (a: string | null | undefined, b: string) => !!a && a.toUpperCase() === b.toUpperCase();
const hasPieces = (book: Book, t: Task) => book.tasks.some((k) => sameID(k.parentID, t.id));

/** The first day among a parent's open pieces. */
function firstPieceDay(book: Book, t: Task): string | undefined {
  const days = piecesOf(book, t.id).filter((p) => !p.completedAt && p.plannedAt).map((p) => dayKey(p.plannedAt!));
  return days.sort()[0];
}

/** After pieces change, a parent is done exactly when all its (remaining) pieces are. */
function settle(writer: Writer, book: Book, parentID: string, done: Map<string, boolean>, removed: Set<string>, now: Date) {
  const parent = book.tasks.find((t) => sameID(t.id, parentID));
  if (!parent || removed.has(parent.id.toUpperCase())) return;
  const kids = piecesOf(book, parent.id).filter((k) => !removed.has(k.id.toUpperCase()));
  if (!kids.length) return;
  const all = kids.every((k) => done.get(k.id.toUpperCase()) ?? !!k.completedAt);
  const was = done.get(parent.id.toUpperCase()) ?? !!parent.completedAt;
  if (all && !was) writer.set(`task_${parent.id}`, { completedAt: nowISO(now) });
  if (!all && was) writer.set(`task_${parent.id}`, { completedAt: null });
}

function findList(book: Book, id: string): StockList {
  const list = book.lists.find((l) => sameID(l.id, id));
  if (!list) throw new Error(`リストが見つかりません: ${id}。先に get_lists で id を確かめてください。`);
  return list;
}

function findItem(book: Book, id: string): ListItem {
  const item = book.items.find((i) => sameID(i.id, id));
  if (!item) throw new Error(`リストの項目が見つかりません: ${id}。先に get_lists で id を確かめてください。`);
  return item;
}

/** Mirrors Notebook.setItemDone in Lists.swift. A trip made from the whole list is done when the last open
 *  thing is checked off, and opens again if that check is undone. `doneNow` carries this batch's checks. */
function checkItem(writer: Writer, book: Book, item: ListItem, done: boolean, now: Date, doneNow: Map<string, string | null>) {
  const previous = doneNow.has(item.id.toUpperCase()) ? doneNow.get(item.id.toUpperCase()) : item.doneAt ?? null;
  if (!!previous === done) return;
  const stamp = done ? nowISO(now) : null;
  writer.set(`item_${item.id}`, { doneAt: stamp, updatedAt: nowISO(now) });
  doneNow.set(item.id.toUpperCase(), stamp);
  const trips = book.tasks.filter((t) => sameID(t.listID, item.listID));
  if (done) {
    const open = book.items.some((i) => sameID(i.listID, item.listID)
      && !(doneNow.has(i.id.toUpperCase()) ? doneNow.get(i.id.toUpperCase()) : i.doneAt));
    if (open) return;
    for (const t of trips) if (!t.completedAt && t.createdAt <= stamp!) writer.set(`task_${t.id}`, { completedAt: stamp });
  } else if (previous) {
    for (const t of trips) if (t.completedAt === previous) writer.set(`task_${t.id}`, { completedAt: null });
  }
}

/** A thing's notes and links as read back: each note with the day it was written, each link with its name. */
function notesAndLinks(item: ListItem) {
  const notes = itemNotes(item), links = itemLinks(item);
  return {
    notes: notes.length ? notes.map((n) => ({ id: n.id, text: n.text, day: dayKey(n.createdAt) })) : undefined,
    links: links.length ? links.map((l) => ({ id: l.id, title: l.title || undefined, url: l.url })) : undefined,
  };
}

const LINK = {
  type: "object",
  properties: { url: { type: "string" }, title: { type: "string", description: "リンク名（任意。例：参考資料、問い合わせ先、Claudeとの会話）" } },
  required: ["url"],
};

/** Links given to a tool, with ids. Empty addresses are left out. */
function newLinks(input: unknown): ItemLink[] {
  if (input === undefined || input === null) return [];
  if (!Array.isArray(input)) throw new Error("links は { url, title } の配列で渡してください。");
  return input.map((l: any) => ({
    id: l?.id ? String(l.id).toUpperCase() : newID(), url: String(l?.url ?? "").trim(), title: String(l?.title ?? "").trim(),
  })).filter((l) => l.url);
}

/** Notes given to a tool as text, each written now. */
function newNotes(input: unknown, now: Date): ItemNote[] {
  if (input === undefined || input === null) return [];
  if (!Array.isArray(input)) throw new Error("notes は文字列の配列で渡してください。");
  return input.map((text) => String(typeof text === "object" && text ? (text as any).text ?? "" : text ?? ""))
    .filter((text) => text.trim()).map((text) => ({ id: newID(), text, createdAt: nowISO(now) }));
}

function listView(book: Book, list: StockList, history: boolean) {
  const mine = book.items.filter((i) => sameID(i.listID, list.id));
  const plan = (item: ListItem) => {
    const t = book.tasks.filter((t) => sameID(t.listItemID, item.id) && !t.completedAt)
      .sort((a, b) => (a.plannedAt ?? "9999").localeCompare(b.plannedAt ?? "9999"))[0];
    return t ? { id: t.id, kind: t.isEvent ? "event" : "task", date: t.plannedAt ? dayKey(t.plannedAt) : "anytime" } : undefined;
  };
  const brief = (item: ListItem) => ({
    id: item.id, title: item.title, group: item.group || undefined, ...notesAndLinks(item),
    place: item.place || undefined, plan: plan(item),
  });
  const trip = book.tasks.find((t) => sameID(t.listID, list.id) && !t.completedAt);
  const done = mine.filter((i) => i.doneAt).sort((a, b) => b.doneAt!.localeCompare(a.doneAt!));
  return {
    id: list.id, name: list.name, updated: dayKey(lastChange(book, list)),
    open: mine.filter((i) => !i.doneAt).map(brief),
    trip: trip ? { id: trip.id, date: trip.plannedAt ? dayKey(trip.plannedAt) : "anytime", ...listProgress(book, trip) } : undefined,
    doneCount: done.length,
    done: history ? done.slice(0, 30).map((i) => ({ id: i.id, title: i.title, doneDay: dayKey(i.doneAt!), ...notesAndLinks(i) })) : undefined,
  };
}

function day(book: Book, key: string) {
  return { date: key, items: agenda(book, key) };
}

function leftovers(book: Book, today: string) {
  return book.tasks.filter((t) => !t.completedAt && !t.isEvent && t.plannedAt && dayKey(t.plannedAt) < today)
    .map((t) => ({ ...taskItem(t, book), plannedDay: dayKey(t.plannedAt!) }));
}

/** Mirrors Notebook.projectDeadline: a top-level task without its own deadline goes by its project's. */
function projectDeadline(book: Book, t: Task): string | undefined {
  if (t.deadline || t.parentID || t.isEvent || !t.project) return undefined;
  return book.projects.find((p) => sameKey(p.name, t.project))?.deadline ?? undefined;
}

/** Due today or earlier and not planned for today (those are already in today's list). ★ alone never
 * makes a task due: it marks what cannot be dropped, as in the app. A task without its own deadline goes by
 * its project's (marked `projectDeadline`). */
function required(book: Book, today: string) {
  return book.tasks.filter((t) => {
    if (t.completedAt || t.isEvent || (t.plannedAt && dayKey(t.plannedAt) === today)) return false;
    // A task in pieces with a piece today is already in today's list.
    if (hasPieces(book, t) && firstPieceDay(book, t) === today) return false;
    const due = t.deadline ?? projectDeadline(book, t);
    return due ? dayKey(due) <= today : false;
  }).map((t) => {
    const fromProject = projectDeadline(book, t);
    return fromProject ? { ...taskItem(t, book), deadline: dayKey(fromProject), projectDeadline: true } : taskItem(t, book);
  });
}

/** 期間タスク whose stretch holds today and that are not on today's list already, last day first. */
function inPeriod(book: Book, today: string) {
  return book.tasks.filter((t) => !t.completedAt && !t.isEvent && !t.parentID && t.periodStart && t.deadline
    && dayKey(t.periodStart) <= today && today <= dayKey(t.deadline)
    && !(t.plannedAt && dayKey(t.plannedAt) === today) && !(hasPieces(book, t) && firstPieceDay(book, t) === today))
    .sort((a, b) => a.deadline!.localeCompare(b.deadline!))
    .map((t) => taskItem(t, book));
}

/** ★ tasks still open and not due yet, nearest deadline first: kept together below today's plan in the app. */
function musts(book: Book, today: string) {
  return book.tasks.filter((t) => t.isMust && !t.completedAt && !t.isEvent && !t.parentID
    && !(t.deadline && dayKey(t.deadline) <= today))
    .sort((a, b) => (a.deadline ? dayKey(a.deadline) : "9999").localeCompare(b.deadline ? dayKey(b.deadline) : "9999"))
    .map((t) => taskItem(t, book));
}

export const tools: Tool[] = [
  {
    name: "get_today",
    title: "今日を読む",
    description:
      "今日の時間割（タスク・イベント・ルーティン、時刻順。kind で見分ける）、今日までの締切（締切が今日・過ぎたもので今日の予定に入っていないもの）、" +
      "必須（★＝本人が落とせないと決めたもの。締切が来るまでは今日に割り込まない。締切の近い順）、前の日から残っているタスク、" +
      "periods（期間タスクのうち今日が期間に入っているもの。period は from〜to、to が締切）を返す。各項目の id を他のツールに渡す。書き換える前にまずこれを呼ぶ。" +
      "handoff は本人が「Claude にやってほしい」と書き残した依頼。held はルーティンのうち睡眠・仕事など時間を押さえているだけのもの。",
    inputSchema: { type: "object", properties: {} },
    run: (_, { book, now }) => {
      const today = todayKey(now);
      return {
        result: {
          ...day(book, today), required: required(book, today), musts: musts(book, today), leftovers: leftovers(book, today),
          periods: inPeriod(book, today),
        },
      };
    },
  },
  {
    name: "get_days",
    title: "日付を指定して読む",
    description: "指定した日から数日分の時間割を返す（最大31日）。週の予定を見るときは days=7。",
    inputSchema: {
      type: "object",
      properties: { start: DATE, days: { type: "integer", minimum: 1, maximum: 31, description: "日数。既定は1" } },
      required: ["start"],
    },
    run: ({ start, days }, { book }) => {
      validDate(start);
      if (start === "anytime") throw new Error("日付なしのタスクは get_anytime で読めます。");
      const n = Math.max(1, Math.min(31, Number(days ?? 1)));
      return { result: Array.from({ length: n }, (_, i) => day(book, addDays(start, i))) };
    },
  },
  {
    name: "get_anytime",
    title: "日付なしのタスクを読む",
    description: "日付を決めていない未完了のタスク（「いつでも」）を返す。子タスクは parent に親が入る（親タスク自体は日付を持たないので、get_task で読む）。",
    inputSchema: { type: "object", properties: {} },
    run: (_, { book }) => ({
      result: book.tasks.filter((t) => !t.completedAt && !t.isEvent && !t.plannedAt && !hasPieces(book, t)).map((t) => taskItem(t, book)),
    }),
  },
  {
    name: "get_task",
    title: "タスクを1つ詳しく読む",
    description: "1つのタスクを読む。子タスクに分かれたタスク（親）なら pieces に子タスクが順に入る。子タスクなら parent に親が入る。",
    inputSchema: { type: "object", properties: { id: { type: "string" } }, required: ["id"] },
    run: ({ id }, { book }) => ({ result: taskItem(find(book, id), book) }),
  },
  {
    name: "add_tasks",
    title: "タスク・イベントを足す",
    description:
      "タスクかイベントを追加する。date を省くと今日、\"anytime\" で日付なし（タスクのみ）。同じものを二重に足さないよう、先に get_today / get_days で確認する。" +
      "kind=\"event\" はその日にある予定（買い物、人に会う）で、必須や締切はなく、やり残しにもならない。くり返すものは add_routine でルーティンにする。" +
      "parent にタスクの id を渡すと、そのタスクの子タスクとして足す（子タスクの date を省くと日付なし。ただし最初の子タスクは親の日付と時間を引き継ぎ、親は締切と必須だけを持つ形になる）。" +
      "after にタスクの id を渡すと、そのタスクの次（つながり）として足す。前のタスクが済むまで候補に出ない。before で、そのタスクの前に足す（それより先に必要なこと）。date を省くと日付なし。" +
      "「12月中に」のように期間のあるものは期間タスクにする：period_from に始まりの日、deadline に終わりの日（その日が締切）。期間が始まるまでは候補に出ない。期間タスクは予定日を持たない（date は無視）。日付（date）は決めなければ省く。" +
      "event にイベントの id を渡すと、そのイベントの関連タスク（旅行の準備など）として足す。締切は省くとイベントの日、date を省くと日付なし。",
    inputSchema: {
      type: "object",
      properties: {
        tasks: {
          type: "array", minItems: 1,
          items: {
            type: "object",
            properties: {
              title: { type: "string" }, date: DATE, time: TIME, project: { type: "string" },
              kind: { type: "string", enum: ["task", "event"], description: "task（既定）か event" },
              must: { type: "boolean", description: "本人が必須と決めたものだけ true（タスクのみ）" },
              deadline: { type: "string", description: "締切 YYYY-MM-DD（期間タスクなら期間の終わりの日）" },
              period_from: { type: "string", description: "期間タスクの始まりの日 YYYY-MM-DD。deadline と合わせて使う" },
              event: { type: "string", description: "関連タスクにするときのイベントの id" },
              memo: { type: "string", description: "本人用のメモ" },
              handoff: { type: "string", description: "Claude への引き継ぎ" },
              parent: { type: "string", description: "子タスクにするときの親タスクの id" },
              after: { type: "string", description: "つながりで、このタスクの次に足すときの前のタスクの id" },
              before: { type: "string", description: "つながりで、このタスクの前に足すときのタスクの id" },
              from_item: { type: "string", description: "リストの項目から予定にするときのその項目の id。予定が済むと項目は履歴に移る。項目のメモとリンクは予定から見える（get_task の fromItem）ので写さなくてよい" },
              from_list: { type: "string", description: "リスト全体をチェックしながら進めるタスク（買い物など）にするときのリストの id。全部チェックすると完了（タスクのみ）" },
            },
            required: ["title"],
          },
        },
      },
      required: ["tasks"],
    },
    run: ({ tasks }, { records, book, now }) => {
      const writer = new Writer(records, "claude", now.getTime());
      const added: string[] = [];
      const newPieces = new Map<string, number>();
      for (const input of tasks as Args[]) {
        const title = String(input.title ?? "").trim();
        if (!title) throw new Error("title が空のタスクがあります。");
        const parent = input.parent ? find(book, input.parent) : undefined;
        const isEvent = input.kind === "event";
        const anchor = input.after ? find(book, input.after) : input.before ? find(book, input.before) : undefined;
        const forEvent = input.event ? find(book, input.event) : undefined;
        if (forEvent && (!forEvent.isEvent || isEvent || parent)) {
          throw new Error("関連タスクは、イベントの id を event に渡して、子タスクでもイベントでもないタスクとして足します。");
        }
        if (anchor && (parent || isEvent || anchor.parentID || anchor.isEvent)) {
          throw new Error("つながり（after / before）は、子タスクでもイベントでもないタスクどうしで作れます。");
        }
        if (parent) {
          if (parent.parentID) throw new Error("子タスクの下に子タスクは作れません。親タスクの id を渡してください。");
          if (parent.isEvent || isEvent) throw new Error("イベントには子タスクを作れません。");
        }
        const earlier = parent ? piecesOf(book, parent.id) : [];
        const count = parent ? (newPieces.get(parent.id) ?? 0) : 0;
        const first = !!parent && earlier.length === 0 && count === 0;
        // A piece without a date has none, except the first, which takes over its parent's day and time.
        let date = input.date ?? (parent ? (first && parent.plannedAt ? dayKey(parent.plannedAt) : "anytime") : anchor || forEvent ? "anytime" : todayKey(now));
        let time = input.time ?? (first && parent && input.date === undefined ? parent.scheduledTime ?? "" : "");
        validDate(date); validTime(time);
        if (isEvent && date === "anytime") throw new Error("イベントには日付が必要です。");
        if (input.deadline) validDate(input.deadline);
        if (input.period_from) {
          validDate(input.period_from);
          if (isEvent || parent || !input.deadline || input.deadline === "anytime" || input.period_from === "anytime") {
            throw new Error("期間タスクは、子タスクでもイベントでもないタスクに、period_from（始まり）と deadline（終わり）の両方を渡して作ります。");
          }
          if (input.period_from > input.deadline) throw new Error("period_from は deadline より前の日にしてください。");
        }
        const item = input.from_item ? findItem(book, input.from_item) : undefined;
        const list = input.from_list ? findList(book, input.from_list) : undefined;
        if (list && (isEvent || parent)) throw new Error("リスト全体からはタスク（子タスクでないもの）だけを作れます。");
        const id = newID();
        const values: Args = {
          alive: true, id, title, scheduledTime: date === "anytime" ? "" : String(time).trim(),
          isMust: isEvent || parent ? false : !!input.must, isEvent, effort: "medium",
          project: parent ? parent.project ?? "" : input.project ?? anchor?.project ?? forEvent?.project ?? "", memo: input.memo ?? "",
          handoff: input.handoff ?? "", resumeNote: "", createdAt: nowISO(now), notify: true,
        };
        if (date !== "anytime") values.plannedAt = dayToISO(date);
        if (item) values.listItemID = item.id;
        if (anchor && input.after) {
          // What came after it now comes after the new one.
          values.follows = anchor.id;
          for (const t of book.tasks) if (sameID(t.follows, anchor.id)) writer.set(`task_${t.id}`, { follows: id });
        } else if (anchor) {
          if (anchor.follows) values.follows = anchor.follows;
          writer.set(`task_${anchor.id}`, { follows: id });
        }
        if (list) values.listID = list.id;
        if (!isEvent && !parent && input.deadline && input.deadline !== "anytime") values.deadline = dayToISO(input.deadline);
        // A 期間タスク has no planned day: the stretch says when.
        if (input.period_from) { values.periodStart = dayToISO(input.period_from); delete values.plannedAt; }
        if (forEvent) {
          values.eventID = forEvent.id;
          if (!values.deadline && forEvent.plannedAt) values.deadline = forEvent.plannedAt;
        }
        if (parent) {
          values.parentID = parent.id;
          values.rank = Math.max(-1, ...earlier.map((p) => p.rank ?? 0)) + 1 + count;
          newPieces.set(parent.id, count + 1);
          const parentValues: Args = {};
          if (first) Object.assign(parentValues, { plannedAt: null, scheduledTime: "" });
          if (parent.completedAt) parentValues.completedAt = null;
          if (Object.keys(parentValues).length) writer.set(`task_${parent.id}`, parentValues);
        }
        writer.set(`task_${id}`, values);
        added.push(id);
      }
      return { result: { added }, changes: writer.changes };
    },
  },
  {
    name: "update_task",
    title: "タスクを直す",
    description:
      "タスクやイベントの名前・日付・時間帯・プロジェクト・必須・締切・期間・メモ・引き継ぎ・種類を書き換える。渡した欄だけ変わる。" +
      "期間タスクにするには period_from（始まり）と deadline（終わり）（予定日は外れる）、期間をやめるには period_from を空文字に（締切は残る）。" +
      'date="anytime" で日付と時間を外す。引き継ぎ（handoff）は対応したら memo に何をしたか書いてから空にする。',
    inputSchema: {
      type: "object",
      properties: {
        id: { type: "string" }, title: { type: "string" }, date: DATE, time: TIME, project: { type: "string" },
        must: { type: "boolean" }, deadline: { type: "string", description: 'YYYY-MM-DD、空文字で締切を外す（期間タスクなら期間ごと外れる）' },
        period_from: { type: "string", description: "期間タスクの始まりの日 YYYY-MM-DD、空文字で期間をやめる" },
        memo: { type: "string" }, handoff: { type: "string" },
        kind: { type: "string", enum: ["task", "event"], description: "種類を変える。event にすると必須と締切は外れる" },
        unlink: { type: "boolean", description: "true でつながりから外す（前後のタスクはつながったまま）" },
      },
      required: ["id"],
    },
    run: (args, { records, book, now }) => {
      const task = find(book, args.id);
      if (hasPieces(book, task) && (args.date !== undefined || args.time !== undefined || args.kind === "event")) {
        throw new Error("子タスクに分かれたタスクには日付がありません。子タスクの日付を変えてください（get_task で子タスクの id がわかります）。");
      }
      if (task.parentID && (args.must !== undefined || args.deadline !== undefined || args.project !== undefined || args.period_from || args.kind === "event")) {
        throw new Error("子タスクには必須・締切・期間・プロジェクトはありません（親タスクのものを使います）。");
      }
      const writer = new Writer(records, "claude", now.getTime());
      const values: Args = {};
      if (args.title !== undefined) {
        if (!String(args.title).trim()) throw new Error("タスク名は空にできません。");
        values.title = String(args.title).trim();
      }
      if (args.date !== undefined) {
        validDate(args.date);
        values.plannedAt = args.date === "anytime" ? null : dayToISO(args.date);
        if (args.date === "anytime") values.scheduledTime = "";
      }
      if (args.time !== undefined) { validTime(args.time); values.scheduledTime = String(args.time).trim(); }
      for (const key of ["project", "memo", "handoff"]) if (args[key] !== undefined) values[key] = String(args[key]);
      if (args.must !== undefined) values.isMust = !!args.must;
      if (args.deadline !== undefined) {
        if (args.deadline) validDate(args.deadline);
        values.deadline = args.deadline ? dayToISO(args.deadline) : null;
      }
      if (args.period_from !== undefined) {
        if (args.period_from) {
          validDate(args.period_from);
          const end = args.deadline !== undefined ? args.deadline : task.deadline ? dayKey(task.deadline) : "";
          if (!end || end === "anytime" || args.period_from === "anytime") throw new Error("期間タスクには終わりの日（deadline）が必要です。");
          if (args.period_from > end) throw new Error("period_from は deadline より前の日にしてください。");
          values.periodStart = dayToISO(args.period_from);
          // With a stretch, the planned day goes.
          Object.assign(values, { plannedAt: null, scheduledTime: "" });
        } else {
          values.periodStart = null;
        }
      }
      // Without a deadline there is no stretch either.
      if (args.deadline !== undefined && !args.deadline && task.periodStart) values.periodStart = null;
      if (args.kind !== undefined) values.isEvent = args.kind === "event";
      if (args.unlink) {
        for (const t of book.tasks) if (sameID(t.follows, task.id)) writer.set(`task_${t.id}`, { follows: task.follows ?? null });
        values.follows = null;
      }
      if (args.kind !== undefined ? args.kind === "event" : task.isEvent) {
        const planned = "plannedAt" in values ? values.plannedAt : task.plannedAt;
        if (!planned) throw new Error("イベントには日付が必要です。");
        for (const key of ["isMust", "deadline", "periodStart"]) delete values[key];
        if (args.kind === "event") Object.assign(values, { isMust: false, deadline: null, periodStart: null });
      }
      if (!Object.keys(values).length) return { result: { changed: false } };
      writer.set(`task_${task.id}`, values);
      return { result: { changed: true, id: task.id }, changes: writer.changes };
    },
  },
  {
    name: "set_done",
    title: "完了・未完了にする",
    description:
      "タスクを完了（done=true）または未完了に戻す。イベントには「済んだ」印として付く。複数まとめて渡せる。" +
      "子タスクがすべて済むと親タスクも完了になる。親タスクを完了にすると残りの子タスクもまとめて完了になる。",
    inputSchema: { type: "object", properties: { ids: IDS, done: { type: "boolean" } }, required: ["ids", "done"] },
    run: ({ ids, done }, { records, book, now }) => {
      const writer = new Writer(records, "claude", now.getTime());
      const state = new Map<string, boolean>();
      const parents = new Set<string>();
      for (const id of ids as string[]) {
        const task = find(book, id);
        const pieces = piecesOf(book, task.id);
        if (pieces.length) {
          if (done) {
            for (const p of pieces) if (!p.completedAt) { writer.set(`task_${p.id}`, { completedAt: nowISO(now) }); state.set(p.id.toUpperCase(), true); }
          } else if (task.completedAt) {
            // Reopen the pieces finished together with it, or else the last one finished.
            const together = pieces.filter((p) => p.completedAt === task.completedAt);
            const last = [...pieces].filter((p) => p.completedAt).sort((a, b) => b.completedAt!.localeCompare(a.completedAt!))[0];
            for (const p of together.length ? together : last ? [last] : []) {
              writer.set(`task_${p.id}`, { completedAt: null }); state.set(p.id.toUpperCase(), false);
            }
          }
        }
        writer.set(`task_${task.id}`, { completedAt: done ? nowISO(now) : null });
        state.set(task.id.toUpperCase(), !!done);
        if (task.parentID) parents.add(task.parentID);
      }
      for (const parent of parents) settle(writer, book, parent, state, new Set(), now);
      // Mirrors Notebook.settleListItems: a thing a plan was made from follows it into the list's history.
      for (const [key, isDone] of state) {
        const task = book.tasks.find((t) => t.id.toUpperCase() === key);
        const item = task?.listItemID ? book.items.find((i) => sameID(i.id, task.listItemID!)) : undefined;
        if (!task || !item || isDone === !!task.completedAt) continue;
        if (isDone && !item.doneAt) writer.set(`item_${item.id}`, { doneAt: nowISO(now) });
        if (!isDone && item.doneAt && item.doneAt === task.completedAt) writer.set(`item_${item.id}`, { doneAt: null });
      }
      return { result: { updated: ids.length }, changes: writer.changes };
    },
  },
  {
    name: "remove_tasks",
    title: "タスクを消す",
    description: "タスクを削除する。親タスクを消すと子タスクも消える。終わったものは消さずに set_done。消すのは間違えて入れたときだけ。先に本人に確認する。",
    inputSchema: { type: "object", properties: { ids: IDS }, required: ["ids"] },
    run: ({ ids }, { records, book, now }) => {
      const writer = new Writer(records, "claude", now.getTime());
      const removed = new Set<string>();
      const parents = new Set<string>();
      for (const id of ids as string[]) {
        const task = find(book, id);
        // What came after it now follows what came before it, so the つながり stays whole.
        for (const t of book.tasks) if (sameID(t.follows, task.id)) writer.set(`task_${t.id}`, { follows: task.follows ?? null });
        // An event's 関連タスク stay, on their own.
        for (const t of book.tasks) if (sameID(t.eventID, task.id)) writer.set(`task_${t.id}`, { eventID: null });
        for (const t of [task, ...piecesOf(book, task.id)]) { writer.set(`task_${t.id}`, { alive: false }); removed.add(t.id.toUpperCase()); }
        if (task.parentID) parents.add(task.parentID);
      }
      for (const parent of parents) settle(writer, book, parent, new Map(), removed, now);
      return { result: { removed: ids.length }, changes: writer.changes };
    },
  },
  {
    name: "add_routine",
    title: "ルーティンを作る",
    description:
      "くり返しの予定（ルーティン）を作る。weekdays は 1=日曜〜7=土曜（省くと毎日）、time は時間帯 \"19:00-20:30\"（省くと時間なし）。" +
      "held=true は睡眠・仕事など時間を押さえるだけのもの（チェックも通知もない）。本人に頼まれたときに作る。",
    inputSchema: {
      type: "object",
      properties: {
        title: { type: "string" }, time: TIME, project: { type: "string" }, memo: { type: "string" },
        weekdays: { type: "array", items: { type: "integer", minimum: 1, maximum: 7 }, description: "1=日曜〜7=土曜" },
        held: { type: "boolean", description: "時間を押さえるだけ（睡眠・仕事）" },
        notify: { type: "boolean", description: "通知する（既定は true）" },
        rest_on_events: REST_ON_EVENTS,
      },
      required: ["title"],
    },
    run: (args, { records, now }) => {
      const title = String(args.title ?? "").trim();
      if (!title) throw new Error("title が空です。");
      const time = String(args.time ?? "").trim();
      validTime(time);
      const weekdays = validWeekdays(args.weekdays) ?? [1, 2, 3, 4, 5, 6, 7];
      const held = !!args.held;
      const writer = new Writer(records, "claude", now.getTime());
      const id = newID();
      writer.set(`routine_${id}`, {
        alive: true, id, title, project: String(args.project ?? ""), memo: String(args.memo ?? ""), weekdays, time,
        notify: held ? false : args.notify !== false, isBlock: held, isPaused: false, createdAt: nowISO(now),
        restOnEvents: restWords(args.rest_on_events),
      });
      return { result: { added: id }, changes: writer.changes };
    },
  },
  {
    name: "update_routine",
    title: "ルーティンを直す",
    description: "ルーティンの名前・曜日・時間帯・プロジェクト・メモ・通知・一時停止（paused）・休みにする予定の言葉（rest_on_events）を書き換える。渡した欄だけ変わる。やめるときは paused=true（記録は残る）。",
    inputSchema: {
      type: "object",
      properties: {
        id: { type: "string" }, title: { type: "string" }, time: TIME, project: { type: "string" }, memo: { type: "string" },
        weekdays: { type: "array", items: { type: "integer", minimum: 1, maximum: 7 } },
        notify: { type: "boolean" }, paused: { type: "boolean" }, rest_on_events: REST_ON_EVENTS,
      },
      required: ["id"],
    },
    run: (args, { records, book, now }) => {
      const routine = book.routines.find((r) => r.id.toUpperCase() === String(args.id).toUpperCase());
      if (!routine) throw new Error(`ルーティンが見つかりません: ${args.id}`);
      const values: Args = {};
      if (args.title !== undefined) {
        if (!String(args.title).trim()) throw new Error("名前は空にできません。");
        values.title = String(args.title).trim();
      }
      if (args.time !== undefined) { validTime(String(args.time)); values.time = String(args.time).trim(); }
      if (args.weekdays !== undefined) values.weekdays = validWeekdays(args.weekdays) ?? routine.weekdays;
      for (const key of ["project", "memo"]) if (args[key] !== undefined) values[key] = String(args[key]);
      if (args.notify !== undefined) values.notify = !!args.notify;
      if (args.paused !== undefined) values.isPaused = !!args.paused;
      if (args.rest_on_events !== undefined) values.restOnEvents = restWords(args.rest_on_events);
      if (!Object.keys(values).length) return { result: { changed: false } };
      const writer = new Writer(records, "claude", now.getTime());
      writer.set(`routine_${routine.id}`, values);
      return { result: { changed: true, id: routine.id }, changes: writer.changes };
    },
  },
  {
    name: "get_packages",
    title: "パッケージを読む",
    description: "パッケージ（旅行の準備など、決まった子タスクのセット）の一覧。items は子タスクの名前を順に。",
    inputSchema: { type: "object", properties: {} },
    run: (_, { book }) => ({ result: book.packages.map((p) => ({ id: p.id, name: p.name, items: p.items })) }),
  },
  {
    name: "save_package",
    title: "パッケージを作る・直す",
    description: "パッケージを作る。同じ名前のものがあれば中身を置き換える。日付や締切は持たない。本人に頼まれたときに行う。",
    inputSchema: {
      type: "object",
      properties: { name: { type: "string" }, items: { type: "array", items: { type: "string" }, minItems: 1 } },
      required: ["name", "items"],
    },
    run: ({ name, items }, { records, book, now }) => {
      const title = String(name ?? "").trim();
      const names = (items as unknown[]).map((i) => String(i ?? "").trim()).filter(Boolean);
      if (!title || !names.length) throw new Error("name と items（1つ以上）を渡してください。");
      const writer = new Writer(records, "claude", now.getTime());
      const existing = book.packages.find((p) => p.name === title);
      const id = existing?.id ?? newID();
      writer.set(`package_${id}`, existing ? { items: names } : { alive: true, id, name: title, items: names, createdAt: nowISO(now) });
      return { result: existing ? { changed: true, id } : { added: id }, changes: writer.changes };
    },
  },
  {
    name: "apply_package",
    title: "パッケージを当てはめる",
    description:
      "パッケージの中身を、タスクには子タスクとして、イベントには関連タスク（締切はイベントの日）としてまとめて足す。" +
      "package は id か名前、to はタスクかイベントの id。",
    inputSchema: {
      type: "object",
      properties: { package: { type: "string" }, to: { type: "string" } },
      required: ["package", "to"],
    },
    run: (args, { records, book, now }) => {
      const pkg = book.packages.find((p) => sameID(p.id, String(args.package)) || p.name === String(args.package).trim());
      if (!pkg) throw new Error(`パッケージが見つかりません: ${args.package}。get_packages で確かめてください。`);
      const target = find(book, args.to);
      if (target.parentID) throw new Error("子タスクには当てはめられません。親のタスクかイベントの id を渡してください。");
      const writer = new Writer(records, "claude", now.getTime());
      const earlier = piecesOf(book, target.id);
      const added: string[] = [];
      pkg.items.map((i) => i.trim()).filter(Boolean).forEach((title, index) => {
        const id = newID();
        const createdAt = nowISO(new Date(now.getTime() + index * 1000));
        const values: Args = {
          alive: true, id, title, scheduledTime: "", isMust: false, isEvent: false, effort: "medium",
          project: target.project ?? "", memo: "", handoff: "", resumeNote: "", createdAt, notify: true,
        };
        if (target.isEvent) {
          values.eventID = target.id;
          if (target.plannedAt) values.deadline = target.plannedAt;
        } else {
          values.parentID = target.id;
          values.rank = Math.max(-1, ...earlier.map((p) => p.rank ?? 0)) + 1 + index;
          // The first piece takes over the task's day and time, as in the app.
          if (!earlier.length && index === 0 && target.plannedAt) {
            values.plannedAt = target.plannedAt;
            values.scheduledTime = target.scheduledTime ?? "";
          }
        }
        writer.set(`task_${id}`, values);
        added.push(id);
      });
      if (!target.isEvent && !earlier.length && target.plannedAt) writer.set(`task_${target.id}`, { plannedAt: null, scheduledTime: "" });
      if (!target.isEvent && target.completedAt) writer.set(`task_${target.id}`, { completedAt: null });
      return { result: { added, as: target.isEvent ? "関連タスク" : "子タスク" }, changes: writer.changes };
    },
  },
  {
    name: "get_projects",
    title: "プロジェクトを読む",
    description:
      "プロジェクトの一覧。goal は到達点、deadline は期限、overview は概要、milestones は途中の到達点（チェックポイント）を順に。" +
      "kind は check（できたら印）・count（○回やる）・number（数値を目指す）・tasks（つないだタスクの完了数）。" +
      "タスク・ルーティン・カードは project の名前でプロジェクトにつながる（openTasks に未完了のタスク）。",
    inputSchema: { type: "object", properties: {} },
    run: (_, { book }) => ({
      result: book.projects.map((p) => ({
        id: p.id, name: p.name, goal: p.goal, deadline: p.deadline ? dayKey(p.deadline) : undefined, overview: p.overview || undefined,
        milestones: p.milestones.map((m) => ({
          id: m.id, title: m.title, kind: m.kind, due: m.dueDate ? dayKey(m.dueDate) : undefined, ...progress(book, p, m),
        })),
        openTasks: book.tasks.filter((t) => !t.completedAt && !t.isEvent && !t.parentID && sameKey(t.project ?? "", p.name))
          .map((t) => ({ id: t.id, title: t.title })),
      })),
    }),
  },
  {
    name: "set_project",
    title: "プロジェクトを作る・直す",
    description:
      "プロジェクトを作る（id なし、name 必須）か直す（id あり）。渡した欄だけ変わる。deadline は YYYY-MM-DD、空文字で外す。" +
      "名前を変えると、その名前でつながっているタスク・ルーティン・カードの project も新しい名前に移す。本人に頼まれたときに行う。",
    inputSchema: {
      type: "object",
      properties: {
        id: { type: "string" }, name: { type: "string" }, goal: { type: "string", description: "到達点" },
        deadline: { type: "string", description: "期限 YYYY-MM-DD、空文字で外す" }, overview: { type: "string", description: "概要" },
      },
    },
    run: (args, { records, book, now }) => {
      const writer = new Writer(records, "claude", now.getTime());
      const values: Args = {};
      if (args.name !== undefined) {
        if (!String(args.name).trim()) throw new Error("名前は空にできません。");
        values.name = String(args.name).trim();
      }
      for (const key of ["goal", "overview"]) if (args[key] !== undefined) values[key] = String(args[key]);
      if (args.deadline !== undefined) {
        if (args.deadline) validDate(args.deadline);
        values.deadline = args.deadline ? dayToISO(args.deadline) : null;
      }
      if (args.id) {
        const project = findProject(book, args.id);
        if (values.name && book.projects.some((p) => p.id !== project.id && sameKey(p.name, values.name))) {
          throw new Error(`「${values.name}」という名前のプロジェクトがすでにあります。`);
        }
        if (!Object.keys(values).length) return { result: { changed: false } };
        writer.set(`project_${project.id}`, values);
        if (values.name && values.name !== project.name) {
          for (const t of book.tasks) if (sameKey(t.project ?? "", project.name)) writer.set(`task_${t.id}`, { project: values.name });
          for (const r of book.routines) if (sameKey(r.project ?? "", project.name)) writer.set(`routine_${r.id}`, { project: values.name });
          for (const c of book.cards as any[]) if (sameKey(c.project ?? "", project.name)) writer.set(`card_${c.id}`, { project: values.name });
        }
        return { result: { changed: true, id: project.id }, changes: writer.changes };
      }
      if (!values.name) throw new Error("新しいプロジェクトには name が必要です。");
      if (book.projects.some((p) => sameKey(p.name, values.name))) throw new Error(`「${values.name}」という名前のプロジェクトがすでにあります。`);
      const id = newID();
      writer.set(`project_${id}`, { alive: true, id, goal: "", overview: "", origin: "", createdAt: nowISO(now), ...values });
      return { result: { added: id }, changes: writer.changes };
    },
  },
  {
    name: "set_milestone",
    title: "途中の到達点を足す・直す",
    description:
      "プロジェクトの途中の到達点（チェックポイント）を足す（milestone なし、title 必須、最後に入る）か直す（milestone に id）。" +
      "kind は check・count・number・tasks（既定 check）。target は目標の数、current は number なら今の値・count なら手で数えた分。" +
      "done は check の完了、due は YYYY-MM-DD（空文字で外す）。remove=true で消す。本人に頼まれたときに行う。",
    inputSchema: {
      type: "object",
      properties: {
        project: { type: "string", description: "プロジェクトの id" }, milestone: { type: "string", description: "直すときの id" },
        title: { type: "string" }, kind: { type: "string", enum: ["check", "count", "number", "tasks"] },
        target: { type: "number" }, current: { type: "number" }, unit: { type: "string" },
        done: { type: "boolean" }, due: { type: "string" }, remove: { type: "boolean" },
      },
      required: ["project"],
    },
    run: (args, { records, book, now }) => {
      const project = findProject(book, args.project);
      const writer = new Writer(records, "claude", now.getTime());
      if (args.due) validDate(args.due);
      const existing = args.milestone ? project.milestones.find((m) => sameID(m.id, args.milestone)) : undefined;
      if (args.milestone && !existing) throw new Error(`途中の到達点が見つかりません: ${args.milestone}`);
      if (existing && args.remove) {
        writer.set(`project_${project.id}`, { [`ms.${existing.id}`]: null });
        for (const t of book.tasks as any[]) if (sameID(t.milestoneID, existing.id)) writer.set(`task_${t.id}`, { milestoneID: null });
        for (const r of book.routines as any[]) if (sameID(r.milestoneID, existing.id)) writer.set(`routine_${r.id}`, { milestoneID: null });
        return { result: { removed: existing.id }, changes: writer.changes };
      }
      const base: Milestone = existing ?? {
        id: newID(), title: "", kind: "check", target: 1, current: 0, unit: "", isDone: false, createdAt: nowISO(now),
        rank: Math.max(-1, ...project.milestones.map((m) => m.rank)) + 1,
      };
      const next: Milestone = { ...base };
      if (args.title !== undefined) next.title = String(args.title).trim();
      if (!next.title) throw new Error("title が空です。");
      if (args.kind !== undefined) next.kind = args.kind;
      if (args.target !== undefined) next.target = Number(args.target);
      if (args.current !== undefined) next.current = Number(args.current);
      if (args.unit !== undefined) next.unit = String(args.unit);
      if (args.done !== undefined) next.isDone = !!args.done;
      if (args.due !== undefined) next.dueDate = args.due ? dayToISO(args.due) : null;
      const { dueDate, ...rest } = next;
      writer.set(`project_${project.id}`, { [`ms.${next.id}`]: dueDate ? { ...rest, dueDate } : rest });
      return { result: existing ? { changed: true, id: next.id } : { added: next.id }, changes: writer.changes };
    },
  },
  {
    name: "get_routines",
    title: "ルーティンを読む",
    description: "ルーティン（くり返しの予定）の一覧。weekdays は 1=日曜〜7=土曜。isBlock は睡眠・仕事など時間を押さえるだけのもの。",
    inputSchema: { type: "object", properties: {} },
    run: (_, { book }) => ({ result: book.routines.map(({ doneDays, ...r }) => ({ ...r, recentDone: doneDays.slice(-14) })) }),
  },
  {
    name: "check_routine",
    title: "ルーティンにチェックする",
    description: "ルーティンのある日をやった（done=true）／やっていないにする。date はその回の元の日（get_today の originalDay）。",
    inputSchema: {
      type: "object",
      properties: { id: { type: "string" }, date: DATE, done: { type: "boolean" } },
      required: ["id", "date", "done"],
    },
    run: ({ id, date, done }, { records, book, now }) => {
      validDate(date);
      const routine = book.routines.find((r) => r.id.toUpperCase() === String(id).toUpperCase());
      if (!routine) throw new Error(`ルーティンが見つかりません: ${id}`);
      if (routine.isBlock) throw new Error("時間を押さえるだけのルーティンにはチェックを付けません。");
      const writer = new Writer(records, "claude", now.getTime());
      writer.set(`routine_${routine.id}`, { [`done.${date}`]: done ? true : null });
      return { result: { changed: true }, changes: writer.changes };
    },
  },
  {
    name: "skip_routine",
    title: "ルーティンをその日だけ休む",
    description:
      "ルーティンのある回を、その日だけなしにする（祝日・休みの日の「仕事」など）。曜日の設定はそのまま。" +
      "dates はその回の元の日（get_today / get_days の originalDay、ふだんはその日）をいくつでも。skip=false で元に戻す。" +
      "睡眠・仕事のような時間を押さえるだけのルーティンにも使える。",
    inputSchema: {
      type: "object",
      properties: {
        id: { type: "string" },
        dates: { type: "array", items: { type: "string", description: "YYYY-MM-DD（日本時間）" }, minItems: 1 },
        skip: { type: "boolean", description: "false で、休みにしたのを元に戻す（既定 true）" },
      },
      required: ["id", "dates"],
    },
    run: ({ id, dates, skip }, { records, book, now }) => {
      const routine = book.routines.find((r) => r.id.toUpperCase() === String(id).toUpperCase());
      if (!routine) throw new Error(`ルーティンが見つかりません: ${id}`);
      if (!Array.isArray(dates) || !dates.length) throw new Error("dates に日付を1つ以上渡してください。");
      const off = skip !== false;
      const values: Args = {};
      for (const date of dates.map(String)) {
        if (date === "anytime") throw new Error("日付を YYYY-MM-DD で渡してください。");
        validDate(date);
        // An occurrence moved to no day: the app's own way of moving one day of a routine, to nowhere.
        if (off) values[`move.${date}`] = { toDay: "", time: "" };
        else if (routine.moves[date]?.toDay === "") values[`move.${date}`] = null;
      }
      if (!Object.keys(values).length) return { result: { changed: false } };
      const writer = new Writer(records, "claude", now.getTime());
      writer.set(`routine_${routine.id}`, values);
      return { result: { changed: true, id: routine.id, [off ? "skipped" : "restored"]: Object.keys(values).map((k) => k.slice(5)) },
               changes: writer.changes };
    },
  },
  {
    name: "get_board",
    title: "ボードを読む",
    description:
      "ボードのカード（やり方の書き置き）を全部返す。各カードは title・purpose（なぜ）・goal（どうなったら終わり）・detail（手順）。" +
      "タスクやルーティンの project とカードの title が同じ（片方に含まれる）ものは結びついている。進め方を聞かれたら、まずここを見る。",
    inputSchema: { type: "object", properties: {} },
    run: (_, { book }) => ({ result: book.cards.map(({ rank: _, ...c }) => c) }),
  },
  {
    name: "set_board_card",
    title: "カードを書く",
    description: "カードを1枚足す（id なし）か直す（id あり）。渡した欄だけ変わる。新しいカードは一覧の先頭に入る。",
    inputSchema: {
      type: "object",
      properties: {
        id: { type: "string" }, title: { type: "string" }, purpose: { type: "string" },
        goal: { type: "string" }, detail: { type: "string" },
      },
    },
    run: (args, { records, book, now }) => {
      const writer = new Writer(records, "claude", now.getTime());
      const values: Args = {};
      for (const key of ["title", "purpose", "goal", "detail"]) if (args[key] !== undefined) values[key] = String(args[key]);
      if (values.title !== undefined && !values.title.trim()) throw new Error("見出しは空にできません。");
      if (args.id) {
        const card = book.cards.find((c) => c.id.toUpperCase() === String(args.id).toUpperCase());
        if (!card) throw new Error(`カードが見つかりません: ${args.id}`);
        writer.set(`card_${card.id}`, values);
        return { result: { changed: true, id: card.id }, changes: writer.changes };
      }
      if (!values.title) throw new Error("新しいカードには title が必要です。");
      const id = newID();
      const top = Math.min(0, ...book.cards.map((c) => c.rank)) - 1;
      writer.set(`card_${id}`, {
        alive: true, id, title: values.title.trim(), purpose: values.purpose ?? "", goal: values.goal ?? "",
        detail: values.detail ?? "", createdAt: nowISO(now), rank: top,
      });
      return { result: { added: id }, changes: writer.changes };
    },
  },
  {
    name: "get_lists",
    title: "リストを読む",
    description:
      "ストックのリスト（行きたいところ・読みたい本・買うものなど、予定ではない具体的なもののストック）を、アプリで並んでいる順（上から）に読む。" +
      "open にまだの項目、plan にその項目から作った予定、trip にリスト全体から作ったタスク（買い物など）とチェックの進み具合が入る。" +
      "項目の notes はメモ（書いた日つき、いくつでも）、links はリンク（名前つき、いくつでも）。updated はリストの中身が最後に変わった日。" +
      "list に id を渡すと、そのリストの済んだ項目（履歴、メモつき）も入る。",
    inputSchema: { type: "object", properties: { list: { type: "string", description: "履歴まで読みたいリストの id" } } },
    run: ({ list }, { book }) => ({
      result: { lists: book.lists.map((l) => listView(book, l, !!list && sameID(l.id, list))) },
    }),
  },
  {
    name: "add_list_items",
    title: "リストに項目を足す",
    description:
      "リストに項目を足す。list にリストの id、または new_list に新しいリストの名前（同じ名前のリストがあればそこに足す）。" +
      "項目は title（必須）と group（見出し：料理名や売り場、地域、ジャンルなど。まとめて表示される）・notes（メモの配列。目的・手順・結果・補足などを別々に）・" +
      "links（{ url, title } の配列。参考資料・問い合わせ先・会話などを別々に、title は任意の名前）・place（店名や住所）。" +
      "リストは期限のないストックなので、締切や進み具合は持たせない。" +
      "分類は title に【】で書かず group に入れる。同じものを二重に足さないよう、先に get_lists で確認する。",
    inputSchema: {
      type: "object",
      properties: {
        list: { type: "string" }, new_list: { type: "string" },
        items: {
          type: "array", minItems: 1,
          items: {
            type: "object",
            properties: {
              title: { type: "string" }, group: { type: "string", description: "見出し（任意）" },
              notes: { type: "array", items: { type: "string" }, description: "メモ。1つずつ別のメモになる" },
              links: { type: "array", items: LINK },
              place: { type: "string" },
              memo: { type: "string", description: "（旧）メモ1つ。notes を使う" }, link: { type: "string", description: "（旧）リンク1つ。links を使う" },
            },
            required: ["title"],
          },
        },
      },
      required: ["items"],
    },
    run: ({ list, new_list, items }, { records, book, now }) => {
      const writer = new Writer(records, "claude", now.getTime());
      let target: StockList | undefined = list ? findList(book, list) : undefined;
      let created = false;
      if (!target) {
        const name = String(new_list ?? "").trim();
        if (!name) throw new Error("list（リストの id）か new_list（新しいリストの名前）を渡してください。");
        target = book.lists.find((l) => sameKey(l.name, name));
        if (!target) {
          // A new list goes on top, as in the app.
          const rank = Math.min(0, ...book.lists.map((l) => l.rank ?? 0)) - 1;
          target = { id: newID(), name, createdAt: nowISO(now), rank };
          writer.set(`list_${target.id}`, { alive: true, ...target });
          created = true;
        }
      }
      const added: string[] = [];
      (items as Args[]).forEach((input, index) => {
        const title = String(input.title ?? "").trim();
        if (!title) throw new Error("title が空の項目があります。");
        const id = newID();
        // A second apart keeps them in the order given (the app reads whole seconds).
        const createdAt = nowISO(new Date(now.getTime() + index * 1000));
        const notes = newNotes([...(input.memo ? [input.memo] : []), ...(input.notes ?? [])], now)
          .map((n) => ({ ...n, createdAt }));
        const links = newLinks([...(input.link ? [{ url: input.link }] : []), ...(input.links ?? [])]);
        writer.set(`item_${id}`, {
          alive: true, id, listID: target!.id, title, group: String(input.group ?? "").trim(),
          ...noteAndLinkFields(notes, links),
          place: String(input.place ?? "").trim(), createdAt,
        });
        added.push(id);
      });
      return { result: { list: target.id, createdList: created || undefined, added }, changes: writer.changes };
    },
  },
  {
    name: "update_list_item",
    title: "リストの項目を直す・消す",
    description:
      "リストの項目の名前・見出し（group、空文字で外す）・場所・メモ・リンクを書き換える。渡した欄だけ変わる。" +
      "メモは add_notes で足す（済んだ項目にも、結果や補足を足せる）。notes に { id, text } の配列を渡すと全体を置き換える（id のあるものはそのメモを直し、入れなかったメモは消える）。" +
      "リンクも同じく add_links で足し、links で全体を置き換える。" +
      "remove=true で項目を消す（本人に頼まれたときだけ。済んだものは消さずに check_list_items で済みにする）。",
    inputSchema: {
      type: "object",
      properties: {
        id: { type: "string" }, title: { type: "string" }, group: { type: "string" }, place: { type: "string" },
        add_notes: { type: "array", items: { type: "string" }, description: "足すメモ。1つずつ別のメモになる" },
        notes: {
          type: "array", description: "メモ全体（置き換え）",
          items: { type: "object", properties: { id: { type: "string" }, text: { type: "string" } }, required: ["text"] },
        },
        add_links: { type: "array", items: LINK, description: "足すリンク" },
        links: {
          type: "array", description: "リンク全体（置き換え）",
          items: { ...LINK, properties: { id: { type: "string" }, ...LINK.properties } },
        },
        memo: { type: "string", description: "（旧）最初のメモを書き換える" }, link: { type: "string", description: "（旧）最初のリンクを書き換える" },
        remove: { type: "boolean" },
      },
      required: ["id"],
    },
    run: (args, { records, book, now }) => {
      const item = findItem(book, args.id);
      const writer = new Writer(records, "claude", now.getTime());
      if (args.remove) {
        writer.set(`item_${item.id}`, { alive: false });
        writer.set(`list_${item.listID}`, { updatedAt: nowISO(now) });
        return { result: { removed: item.id }, changes: writer.changes };
      }
      const values: Args = {};
      if (args.title !== undefined) {
        if (!String(args.title).trim()) throw new Error("名前は空にできません。");
        values.title = String(args.title).trim();
      }
      for (const key of ["group", "place"]) if (args[key] !== undefined) values[key] = String(args[key]).trim();

      let notes = itemNotes(item), links = itemLinks(item);
      const before = JSON.stringify([notes, links]);
      if (args.notes !== undefined) {
        if (!Array.isArray(args.notes)) throw new Error("notes は { id, text } の配列で渡してください。");
        notes = (args.notes as Args[]).filter((n) => String(n?.text ?? "").trim()).map((n) => {
          const kept = n.id ? notes.find((old) => sameID(old.id, n.id)) : undefined;
          return kept ? { ...kept, text: String(n.text) } : { id: newID(), text: String(n.text), createdAt: nowISO(now) };
        });
      }
      if (args.memo !== undefined) {
        const text = String(args.memo);
        if (notes.length) notes = text.trim() ? [{ ...notes[0], text }, ...notes.slice(1)] : notes.slice(1);
        else notes = newNotes([text], now);
      }
      notes = [...notes, ...newNotes(args.add_notes, now)];
      if (args.links !== undefined) {
        links = newLinks(args.links).map((l) => {
          const kept = links.find((old) => sameID(old.id, l.id));
          return kept ? { ...kept, url: l.url, title: l.title } : l;
        });
      }
      if (args.link !== undefined) {
        const url = String(args.link).trim();
        if (links.length) links = url ? [{ ...links[0], url }, ...links.slice(1)] : links.slice(1);
        else links = newLinks([{ url }]);
      }
      links = [...links, ...newLinks(args.add_links)];
      if (JSON.stringify([notes, links]) !== before) Object.assign(values, noteAndLinkFields(notes, links));

      if (!Object.keys(values).length) return { result: { changed: false } };
      values.updatedAt = nowISO(now);
      writer.set(`item_${item.id}`, values);
      return {
        result: { changed: true, id: item.id, notes: notes.length, links: links.length }, changes: writer.changes,
      };
    },
  },
  {
    name: "check_list_items",
    title: "リストの項目を済みにする・戻す",
    description:
      "リストの項目を済み（done=true、その場で線が引かれ、履歴にも残る）にするか、まだに戻す。複数まとめて渡せる。" +
      "リスト全体から作ったタスク（買い物など）は、まだの項目がなくなると完了になる。",
    inputSchema: { type: "object", properties: { ids: IDS, done: { type: "boolean" } }, required: ["ids", "done"] },
    run: ({ ids, done }, { records, book, now }) => {
      const writer = new Writer(records, "claude", now.getTime());
      const doneNow = new Map<string, string | null>();
      for (const id of ids as string[]) checkItem(writer, book, findItem(book, id), !!done, now, doneNow);
      return { result: { updated: ids.length }, changes: writer.changes };
    },
  },
  {
    name: "get_ideas",
    title: "アイデアを読む",
    description:
      "アイデア（まだタスクにしない思いつき）を新しい順に読む。notes はあとから足したメモ（書いた日つき）。" +
      "bundle は同じような付箋をまとめた束のラベル（同じラベルのものが1つの束）。",
    inputSchema: { type: "object", properties: {} },
    run: (_args, { book }) => ({
      result: {
        ideas: [...book.ideas].sort((a, b) => b.createdAt.localeCompare(a.createdAt)).map((i) => ({
          id: i.id, text: i.text, day: dayKey(i.createdAt), bundle: i.bundle?.trim() || undefined,
          notes: i.notes?.length ? i.notes.map((n) => ({ id: n.id, text: n.text, day: dayKey(n.createdAt) })) : undefined,
        })),
      },
    }),
  },
  {
    name: "add_idea",
    title: "アイデアを書き留める",
    description:
      "アイデア（まだタスクにしない思いつき）を足す。notes にメモをいくつでも添えられる（1つずつ別のメモになる）。" +
      "bundle に今ある束のラベルを渡すと、その束に入る。",
    inputSchema: {
      type: "object",
      properties: {
        text: { type: "string" }, notes: { type: "array", items: { type: "string" } },
        bundle: { type: "string", description: "入れる束のラベル（任意）" },
      },
      required: ["text"],
    },
    run: ({ text, notes, bundle }, { records, now }) => {
      const value = String(text ?? "").trim();
      if (!value) throw new Error("text が空です。");
      const writer = new Writer(records, "claude", now.getTime());
      const id = newID();
      writer.set(`idea_${id}`, {
        alive: true, id, text: value, createdAt: nowISO(now), notes: newNotes(notes, now), bundle: String(bundle ?? "").trim(),
      });
      return { result: { added: id }, changes: writer.changes };
    },
  },
  {
    name: "bundle_ideas",
    title: "アイデアを束ねる・束から外す",
    description:
      "同じようなアイデアの付箋を1つの束にまとめる（label にラベル。同じラベルの束があればそこに入る）。label を空文字にすると束から外す。" +
      "本人に頼まれたときに行う。id は get_ideas で確かめる。",
    inputSchema: {
      type: "object",
      properties: { ids: IDS, label: { type: "string", description: "束のラベル。空文字で束から外す" } },
      required: ["ids", "label"],
    },
    run: ({ ids, label }, { records, book, now }) => {
      const name = String(label ?? "").trim();
      const writer = new Writer(records, "claude", now.getTime());
      for (const id of ids as string[]) {
        const idea = book.ideas.find((i) => sameID(i.id, id));
        if (!idea) throw new Error(`アイデアが見つかりません: ${id}。先に get_ideas で id を確かめてください。`);
        if ((idea.bundle ?? "").trim() !== name) writer.set(`idea_${idea.id}`, { bundle: name });
      }
      return { result: { bundle: name || undefined, updated: ids.length }, changes: writer.changes };
    },
  },
  {
    name: "add_idea_notes",
    title: "アイデアにメモを足す",
    description: "今あるアイデアにメモを足す（継ぎ足し）。1つずつ別のメモになる。id は get_ideas で確かめる。",
    inputSchema: {
      type: "object",
      properties: { id: { type: "string" }, notes: { type: "array", items: { type: "string" }, minItems: 1 } },
      required: ["id", "notes"],
    },
    run: ({ id, notes }, { records, book, now }) => {
      const idea = book.ideas.find((i) => sameID(i.id, id));
      if (!idea) throw new Error(`アイデアが見つかりません: ${id}。先に get_ideas で id を確かめてください。`);
      const added = newNotes(notes, now);
      if (!added.length) throw new Error("notes が空です。");
      const writer = new Writer(records, "claude", now.getTime());
      writer.set(`idea_${idea.id}`, { notes: [...(idea.notes ?? []), ...added], touchedAt: nowISO(now) });
      return { result: { id: idea.id, notes: (idea.notes?.length ?? 0) + added.length }, changes: writer.changes };
    },
  },
];

export const instructions =
  "Horme（本人のタスク管理アプリ）の中身を読み書きする。種類はタスク（その日にやる・単発で終わる）、イベント（その日にある予定。済んだら印を付けられるが、やり残しにはならない）、" +
  "ルーティン（くり返し）、アイデア（まだ決めていない思いつき。メモを継ぎ足せる。同じようなものはラベルつきの束にまとめられる）、リスト（行きたいところ・読みたい本・買うものなど、予定ではない具体的なもののストック。期限や進み具合は持たない。項目ごとにメモとリンクをいくつでも持てる。" +
  "予定にするときは add_tasks の from_item / from_list でつなぐ）。ほかにボード（やり方の書き置き）と、プロジェクト（到達点・期限・途中の到達点を持つ大きな枠）がある。" +
  "大きなタスクは子タスクに分かれていることがある（pieces / parent）。日付と時間は子タスクが持ち、親タスクは締切と必須だけを持つ。子タスクがすべて済むと親も完了になる。" +
  "タスクどうしは「つながり」で前後に結べる（after / next）。次のタスクは前が済むまで候補に出ない。あとから次にやることを足すときは add_tasks の after を使う。" +
  "「○日から○日までの間にやる」ものは期間タスク（period：from〜to、to が締切）。期間が始まるまでは候補に出ず、期間中は毎日その日の画面に出る。" +
  "イベントには関連タスク（forEvent / related）を付けられる。締切はイベントの日。決まった子タスクのセットはパッケージ（get_packages / apply_package）。" +
  "日付は日本時間。書き換える前に get_today / get_days で id と現状を確かめる。" +
  "handoff は本人が「Claude にやってほしい」と残した依頼で、対応したら memo に結果を書いて handoff を空にする。" +
  "変更はアプリと iCloud に数十秒以内に反映される。タスク・イベント・ルーティン・プロジェクト・リストの追加や変更は本人に頼まれたときに行う。頼まれていないのに必須にしたり消したりはしない。";

/** Minimal MCP over HTTP (JSON responses, no sessions), enough for Claude's custom connectors. */
export async function handleMcp(message: any, store: RecordStore, now = new Date()): Promise<any | null> {
  const reply = (result: unknown) => ({ jsonrpc: "2.0", id: message.id, result });
  const fail = (code: number, text: string) => ({ jsonrpc: "2.0", id: message.id ?? null, error: { code, message: text } });
  if (!message || message.jsonrpc !== "2.0" || typeof message.method !== "string") return fail(-32600, "invalid request");
  if (message.id === undefined || message.id === null) return null; // notifications need no reply
  switch (message.method) {
    case "initialize":
      return reply({
        protocolVersion: message.params?.protocolVersion ?? "2025-06-18",
        capabilities: { tools: { listChanged: false } },
        serverInfo: { name: "horme", version: "1.0.0" },
        instructions,
      });
    case "ping":
      return reply({});
    case "tools/list":
      return reply({
        tools: tools.map(({ name, title, description, inputSchema }) => ({ name, title, description, inputSchema })),
      });
    case "tools/call": {
      const tool = tools.find((t) => t.name === message.params?.name);
      if (!tool) return fail(-32602, `unknown tool ${message.params?.name}`);
      try {
        const records = await store.load();
        const { result, changes } = tool.run(message.params?.arguments ?? {}, { records, book: materialize(records), now });
        if (changes?.length) await store.merge(changes);
        return reply({ content: [{ type: "text", text: JSON.stringify(result, null, 1) }] });
      } catch (e) {
        return reply({ isError: true, content: [{ type: "text", text: String((e as Error).message ?? e) }] });
      }
    }
    default:
      return fail(-32601, `method not found: ${message.method}`);
  }
}

export { isAlive };
