const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const { test } = require('node:test');
const source = fs.readFileSync(__dirname + '/JournalSync.gs', 'utf8');
const repairSource = fs.readFileSync(__dirname + '/RepairDuplicateDates.gs', 'utf8');

function harness(initial = []) {
  let locked = false;
  let writeFailure = false;
  const formatCalls = [];
  const journal = makeSheet([['Date'], ...initial]);
  const log = makeSheet([['Submission ID', 'Date']]);
  function makeSheet(rows) {
    return {
      rows,
      getLastRow: () => rows.length,
      appendRow: values => {
        assert(locked);
        if (writeFailure) { writeFailure = false; throw new Error('temporary write failure'); }
        rows.push(values);
      },
      getRange: (row, column, height = 1, width = 1) => ({
        setNumberFormat: format => {
          assert(locked);
          assert.equal(format, '@');
          assert.equal(column, 2);
          assert.equal(width, 9);
          formatCalls.push({row, column, height, width, format});
        },
        getDisplayValues: () => Array.from({length: height}, (_, i) => Array.from({length: width}, (_, j) => String(rows[row - 1 + i]?.[column - 1 + j] ?? ''))),
        getDisplayValue: () => String(rows[row - 1]?.[column - 1] ?? ''),
        setValues: values => {
          assert(locked);
          for (let i = 0; i < height; i++) {
            rows[row - 1 + i] ??= [];
            for (let j = 0; j < width; j++) rows[row - 1 + i][column - 1 + j] = values[i][j];
          }
        },
        createTextFinder: text => ({
          matchEntireCell: () => ({findNext: () => {
            const index = rows.findIndex((value, i) => i >= row - 1 && i < row - 1 + height && String(value[column - 1]) === text);
            return index < 0 ? null : {getRow: () => index + 1};
          }})
        })
      })
    };
  }
  const context = vm.createContext({
    SYNC_TOKEN: 'test-token', SPREADSHEET_ID: 'test-sheet',
    LockService: {getScriptLock: () => ({waitLock: () => {assert(!locked); locked = true;}, releaseLock: () => {locked = false;}})},
    SpreadsheetApp: {openById: () => ({getSheetByName: name => name === 'Journal' ? journal : log}), flush: () => {}},
    ContentService: {MimeType: {JSON: 'json'}, createTextOutput: text => ({setMimeType: () => JSON.parse(text)})}
  });
  vm.runInContext(source, context);
  vm.runInContext(repairSource, context);
  return {
    journal, log, context, formatCalls,
    failLogOnce: () => { writeFailure = true; },
    send: data => context.doPost({postData: {contents: JSON.stringify(data)}})
  };
}
function snapshot(overrides = {}) {
  return {token: 'test-token', submission_id: 's1', date: '2026-10-03', wake_up: '8:00 AM', study_hours: '0', work_hours: '8', did_right: '', learned: '', for_tomorrow: '', journal: 'First paragraph', did_wrong: '', bedtime: '', rating: 3, ...overrides};
}

test('new day appends once; every later Done updates the same row', () => {
  const h = harness();
  for (let i = 0; i < 5; i++) {
    const result = h.send(snapshot({submission_id: 's' + i, journal: 'First paragraph\nAdded ' + i}));
    assert.equal(result.ok, true);
    assert.equal(result.row, 2);
  }
  assert.equal(h.journal.rows.length, 2);
  assert.equal(h.journal.rows[1][7], 'First paragraph\nAdded 4');
});
test('legacy displayed dates and ISO archive dates find existing rows', () => {
  for (const date of ['10/03/26', '10/3/2026', '2026-10-03']) {
    const h = harness([[date, '', '', '', '', '', '', 'Old']]);
    assert.equal(h.send(snapshot()).row, 2);
    assert.equal(h.journal.rows.length, 2);
  }
});
test('exact retry is idempotent and acknowledges date and row', () => {
  const h = harness();
  h.send(snapshot());
  const retry = h.send(snapshot());
  assert.equal(retry.date, '2026-10-03');
  assert.equal(retry.row, 2);
  assert.equal(retry.duplicate, true);
  assert.equal(h.journal.rows.length, 2);
  assert.equal(h.log.rows.length, 2);
});
test('late retry does not overwrite a newer saved snapshot', () => {
  const h = harness();
  h.send(snapshot());
  h.send(snapshot({submission_id: 's2', journal: 'New version'}));
  h.send(snapshot());
  assert.equal(h.journal.rows[1][7], 'New version');
});
test('zero hours, cleared text and absent rating are retained', () => {
  const h = harness();
  h.send(snapshot());
  h.send(snapshot({submission_id: 's2', journal: '', work_hours: '0', rating: null}));
  assert.equal(h.journal.rows[1][2], '0');
  assert.equal(h.journal.rows[1][3], '0');
  assert.equal(h.journal.rows[1][7], '');
  assert.equal(h.journal.rows[1][10], '');
});
test('invalid/ambiguous dates are rejected without any writes', () => {
  for (const date of ['2026-02-30', '2026-13-01', '10/03/26', '', '2026-10-03T00:00:00Z']) {
    const h = harness();
    assert.equal(h.send(snapshot({date})).ok, false);
    assert.equal(h.journal.rows.length, 1);
    assert.equal(h.log.rows.length, 1);
  }
});
test('leap dates and year boundaries normalize strictly', () => {
  const h = harness();
  assert.equal(h.context.canonicalDay('2/29/2024'), '2024-02-29');
  assert.equal(h.context.canonicalDay('2/29/2025'), '');
  assert.equal(h.context.canonicalDay('12/31/25'), '2025-12-31');
  assert.equal(h.context.canonicalDay('01/01/26'), '2026-01-01');
});
test('wrong/empty token and incomplete snapshot cannot clobber the day', () => {
  const h = harness();
  h.send(snapshot());
  for (const invalid of [snapshot({token: 'wrong'}), snapshot({token: ''}), {token: 'test-token', date: '2026-10-03', submission_id: 's2'}, snapshot({rating: 9})]) {
    assert.equal(h.send(invalid).ok, false);
  }
  assert.equal(h.journal.rows[1][7], 'First paragraph');
});
test('submission IDs are searched only in ID column; date conflicts fail', () => {
  const h = harness();
  h.log.rows.push(['different-id', '2026-10-03', 's1']);
  assert.equal(h.send(snapshot()).duplicate, undefined);
  assert.equal(h.send(snapshot({date: '2026-10-02'})).ok, false);
});
test('failed log write then retry still uses the existing row', () => {
  const h = harness();
  h.failLogOnce();
  assert.equal(h.send(snapshot()).ok, false);
  assert.equal(h.send(snapshot()).ok, true);
  assert.equal(h.journal.rows.length, 2);
});
test('retry restores a missing row instead of acknowledging nonexistent backup', () => {
  const h = harness();
  h.send(snapshot());
  h.journal.rows.pop();
  assert.equal(h.send(snapshot()).ok, true);
  assert.equal(h.journal.rows[1][7], 'First paragraph');
});
test('journal starting with equals is stored as literal text, not a formula', () => {
  const h = harness();
  h.send(snapshot({journal: '=not a spreadsheet formula'}));
  assert.equal(h.journal.rows[1][7], "'=not a spreadsheet formula");
});

test('duplicate repair chooses most recently synced full snapshot', () => {
  const h = harness();
  const raw = [Array(12).fill(''), Array(12).fill(''), Array(12).fill('')];
  raw[0][11] = new Date('2026-10-03T23:00:00Z');
  raw[1][11] = new Date('2026-10-03T22:00:00Z');
  raw[2][11] = new Date('2026-10-03T23:30:00Z');
  const plan = h.context.duplicateDatePlan(raw, [['10/03/26'], ['2026-10-03'], ['10/3/2026']]);
  assert.equal(plan.length, 1);
  assert.equal(plan[0].date, '2026-10-03');
  assert.equal(plan[0].latest, 4);
  assert.deepEqual(Array.from(plan[0].rows), [2, 3, 4]);
});
test('duplicate repair supports date serial timestamps and keeps distinct days', () => {
  const h = harness();
  const raw = [Array(12).fill(''), Array(12).fill(''), Array(12).fill('')];
  raw[0][11] = 46298.6;
  raw[1][11] = 46298.8;
  const plan = h.context.duplicateDatePlan(raw, [['10/03/26'], ['2026-10-03'], ['2026-10-02']]);
  assert.equal(plan.length, 1);
  assert.equal(plan[0].latest, 3);
});

test('legacy all-day zero rating is preserved and negatives rejected', () => {
  const h = harness();
  const receipt = h.send(snapshot({rating: 0}));
  assert.equal(receipt.ok, true);
  assert.equal(h.journal.rows[1][10], 0);
  assert.equal(h.send(snapshot({submission_id: 'negative', rating: -1})).ok, false);
});

test('source text fields are formatted as text before values are written', () => {
  const h = harness();
  const result = h.send(snapshot({wake_up: '10:30', bedtime: '1150.'}));
  assert.equal(result.ok, true);
  assert.equal(h.formatCalls.length, 1);
  assert.deepEqual(h.formatCalls[0], {row: 2, column: 2, height: 1, width: 9, format: '@'});
  assert.equal(h.journal.rows[1][1], '10:30');
  assert.equal(h.journal.rows[1][9], '1150.');
});
