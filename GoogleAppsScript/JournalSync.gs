// Keep the deployment's existing SYNC_TOKEN and SPREADSHEET_ID declarations
// above this code. Never commit their values. This file is the tested server body.

function doPost(e) {
  const lock = LockService.getScriptLock();
  try {
    const data = JSON.parse((e.postData && e.postData.contents) || "{}");
    if (!SYNC_TOKEN || data.token !== SYNC_TOKEN) return respond({ ok: false, error: "unauthorized" });
    if (typeof data.date !== "string" || !/^\d{4}-\d{2}-\d{2}$/.test(data.date) || canonicalDay(data.date) !== data.date) {
      return respond({ ok: false, error: "invalid ISO date" });
    }
    const fields = ["wake_up", "study_hours", "work_hours", "did_right", "learned", "for_tomorrow", "journal", "did_wrong", "bedtime"];
    if (fields.some(field => data[field] == null || typeof data[field] !== "string")) {
      return respond({ ok: false, error: "complete journal snapshot required" });
    }
    if (data.rating != null && (!Number.isInteger(data.rating) || data.rating < 0 || data.rating > 5)) {
      return respond({ ok: false, error: "invalid rating" });
    }
    const submissionID = String(data.submission_id || "");
    if (!submissionID) return respond({ ok: false, error: "submission ID required" });

    lock.waitLock(10000);
    const spreadsheet = SpreadsheetApp.openById(SPREADSHEET_ID);
    const journal = spreadsheet.getSheetByName("Journal");
    const syncLog = spreadsheet.getSheetByName("Sync Log");
    if (!journal || !syncLog) throw new Error("Journal or Sync Log tab missing");
    const existingRow = findDateRow(journal, data.date);
    // Exact retry only: restrict the search to the submission-ID column and
    // confirm its logged date. Never acknowledge a different day's ID.
    const logMatch = syncLog.getLastRow() > 1
      ? syncLog.getRange(2, 1, syncLog.getLastRow() - 1, 1).createTextFinder(submissionID).matchEntireCell(true).findNext()
      : null;
    if (logMatch) {
      const loggedDate = syncLog.getRange(logMatch.getRow(), 2).getDisplayValue();
      if (canonicalDay(loggedDate) !== data.date) throw new Error("submission date conflict");
      if (existingRow) return respond({ ok: true, date: data.date, row: existingRow, duplicate: true });
      // If the row was removed, restore it rather than falsely claiming backup.
    }
    const row = existingRow || Math.max(journal.getLastRow() + 1, 2);
    // These nine fields are source text, including ambiguous legacy times/hours.
    // Plain text prevents Sheets turning "12:50" into an invented AM/PM time.
    journal.getRange(row, 2, 1, 9).setNumberFormat("@");
    // Stable date key, independent of script timezone and Date object realms.
    // Full snapshot already contains earlier app text; appending would repeat it.
    journal.getRange(row, 1, 1, 12).setValues([[
      data.date, ...fields.map(field => literalCell(data[field])),
      data.rating == null ? "" : data.rating, new Date()
    ]]);
    SpreadsheetApp.flush();
    if (!logMatch) syncLog.appendRow([submissionID, data.date, new Date()]);
    SpreadsheetApp.flush();
    return respond({ ok: true, date: data.date, row: row });
  } catch (error) {
    return respond({ ok: false, error: String(error) });
  } finally {
    try { lock.releaseLock(); } catch (_) {}
  }
}

function doGet() {
  return respond({ ok: true, service: "Journal Voice Sync" });
}

function canonicalDay(value) {
  const text = String(value).trim();
  let parts = /^(\d{4})-(\d{2})-(\d{2})$/.exec(text);
  let year, month, day;
  if (parts) {
    year = +parts[1]; month = +parts[2]; day = +parts[3];
  } else {
    // This workbook is en_US: displayed dates are month/day/year.
    parts = /^(\d{1,2})\/(\d{1,2})\/(\d{2}|\d{4})$/.exec(text);
    if (!parts) return "";
    month = +parts[1]; day = +parts[2]; year = +parts[3];
    if (year < 100) year += 2000;
  }
  const date = new Date(Date.UTC(year, month - 1, day));
  if (year < 2000 || year > 2099 || date.getUTCFullYear() !== year || date.getUTCMonth() !== month - 1 || date.getUTCDate() !== day) return "";
  return String(year) + "-" + String(month).padStart(2, "0") + "-" + String(day).padStart(2, "0");
}

function findDateRow(sheet, dateKey) {
  const lastRow = sheet.getLastRow();
  if (lastRow < 2) return 0;
  // Read what Sheets displays, not instanceof Date: typed-table cells and
  // dates returned from another execution realm need not be JS Date instances.
  const dates = sheet.getRange(2, 1, lastRow - 1, 1).getDisplayValues();
  for (let index = 0; index < dates.length; index++) {
    if (canonicalDay(dates[index][0]) === dateKey) return index + 2;
  }
  return 0;
}

function literalCell(text) {
  // Apps Script setValues interprets leading '=' as a formula, not journal text.
  return text.startsWith("=") ? "'" + text : text;
}

function respond(body) {
  return ContentService.createTextOutput(JSON.stringify(body)).setMimeType(ContentService.MimeType.JSON);
}
