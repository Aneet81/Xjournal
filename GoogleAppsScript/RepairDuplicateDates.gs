// Owner-only maintenance function, run once in Apps Script's editor.
// Does not add an HTTP route. Uses the same lock as doPost.
function repairDuplicateDates() {
  const lock = LockService.getScriptLock();
  lock.waitLock(30000);
  try {
    const spreadsheet = SpreadsheetApp.openById(SPREADSHEET_ID);
    const journal = spreadsheet.getSheetByName("Journal");
    const count = journal.getLastRow() - 1;
    if (count <= 0) return;
    const range = journal.getRange(2, 1, count, 12);
    const raw = range.getValues();
    const displayed = range.getDisplayValues();
    const plan = duplicateDatePlan(raw, displayed);
    if (!plan.length) { console.log(JSON.stringify({duplicateRowsRemoved: 0})); return; }
    const recovery = spreadsheet.insertSheet("Duplicate Recovery " + Date.now());
    journal.getRange(1, 1, 1, 12).copyTo(recovery.getRange(1, 1, 1, 12));
    recovery.getRange(1, 13).setValue("Original row");
    let recoveryRow = 2;
    // Copy ALL affected snapshots before changing a single original cell.
    for (const group of plan) {
      for (const row of group.rows) {
        journal.getRange(row, 1, 1, 12).copyTo(recovery.getRange(recoveryRow, 1, 1, 12));
        recovery.getRange(recoveryRow++, 13).setValue(row);
      }
    }
    recovery.hideSheet();
    SpreadsheetApp.flush();
    for (const group of plan) {
      if (group.latest !== group.rows[0]) {
        journal.getRange(group.latest, 1, 1, 12).copyTo(journal.getRange(group.rows[0], 1, 1, 12));
      }
      journal.getRange(group.rows[0], 1).setValue(group.date);
    }
    SpreadsheetApp.flush();
    const remove = plan.flatMap(group => group.rows.slice(1)).sort((a, b) => b - a);
    for (const row of remove) journal.deleteRow(row);
    SpreadsheetApp.flush();
    console.log(JSON.stringify({duplicateDates: plan.length, duplicateRowsRemoved: remove.length, recoveryTab: recovery.getName()}));
  } finally {
    lock.releaseLock();
  }
}

function duplicateDatePlan(raw, displayed) {
  const groups = new Map();
  for (let index = 0; index < displayed.length; index++) {
    const date = canonicalDay(displayed[index][0]);
    if (!date) continue;
    if (!groups.has(date)) groups.set(date, []);
    const timestamp = raw[index][11];
    const time = timestamp && typeof timestamp.getTime === "function" ? timestamp.getTime()
      : typeof timestamp === "number" ? (timestamp - 25569) * 86400000 : 0;
    groups.get(date).push({row: index + 2, time: Number.isFinite(time) ? time : 0});
  }
  return Array.from(groups, ([date, rows]) => ({
    date, rows: rows.map(item => item.row),
    latest: rows.reduce((best, item) => item.time >= best.time ? item : best).row
  })).filter(group => group.rows.length > 1);
}
