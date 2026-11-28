# Phone journal-file import

**Document purpose:** Defines the phone uploader, review and local-save contract. Delivery and remaining gates belong to [Status](STATUS.md#phone-journal-file-uploader).

## Flow

Settings → **Import journals** opens the system Files picker. This phase supports PDF, Word `.docx`, UTF-8/UTF-16 text and RTF; older `.doc` must first be saved as `.docx`. Up to ten files, 25 MB each, 500 pages per PDF and 2,500 extracted entries per import. Word extraction reads the main document body (including tables); images, comments, headers and tracked-change meaning are not reconstructed. Rich formatting is converted to plain text.

Extraction runs on the phone without network/model calls. PDFKit reads selectable PDF text; Vision reads scanned pages with no selectable text. Mixed image/text layouts and handwriting can be incomplete. Review is mandatory; this is not a guarantee of perfect transcription. Whole explicit date headings establish boundaries; ambiguous numeric dates and undated text remain review items rather than guesses. The user can correct the date/text or exclude an entry. No AI rewriting or inferred rating is performed. Multiple entries selected for the same date are appended in source order.

Reading shows per-file status and real PDF page progress/percentage. Word/text/RTF use a reading state, not fabricated percentage. Extraction completion is separate from journal-save confirmation. Optional generic local notification requires the user's permission and contains no journal text. Reading pauses when the screen enters background; reopening offers resume. This phase does not promise execution while iOS suspends the app.

## Save and local-only boundary

Confirmation writes actual `DailyEntry` rows, not draft-only entries. Existing dates default excluded. Explicitly including an existing day appends imported text to Journal and preserves its other fields/rating. Reviewed baselines are checked before one atomic save; changed dates reject the entire save. Discard/reselect and review a changed date before retrying. Ordinary today/yesterday editing policy is unchanged.

Imported days carry `documentImportCloudHold` and durable local source fingerprints. The active cloud snapshot and local AI-context/read/organization paths exclude held dates. If an import is added to an existing day, the entire date is held, including later edits, until a separately implemented connection releases it. Existing server copies are not deleted; ordinary dates continue syncing normally. Full local restore-conflict capture retains held rows so restoration cannot silently overwrite them. This is a local additive model change, not a server migration.

The completion screen says how many journal days were saved **on this phone**, offers their dates/text and reports files that failed. No upload, embedding, backend processing or server acknowledgment is claimed. Same-phone source fingerprints prevent replay of the same unchanged file content; renamed identical files are skipped. They do not perform semantic duplicate detection across different/revised documents. No backend runner is added in this phase.

## Recovery, account boundaries and retention

Staged copies and the review draft live in an account-hashed, protected app-private folder excluded from OS backup. Original files in Files remain untouched. Reads use a separate actor; owner and operation checks discard late results after account/session changes. The existing account-bound journal-store restriction remains in force; this does not enable general same-phone account switching.

Completed file reads/review survive reopening. Interrupted reading resumes from the interrupted file; completed files are retained. Unsupported, locked, damaged or unreadable files show per-file errors and retry/reselection. A failed file does not block reviewing good files. Failed save/receipt-report writes retain recoverable state; committed per-entry source fingerprints prevent duplicate application after a lost report. Corrupt draft recovery offers discarding only the app-owned temporary import.

After save, the completed report retains dates/source identifiers and counts, clears text/baseline copies and removes staged files. Cleanup failures are visible and retried on reopen. Discard removes temporary app-owned copies/report without changing saved journals or original files. Unfinished imports older than seven days are removed when next opened; no exact-time background deletion is promised. Saved journal entries remain under the app's normal account and deletion rules. Retaining another private permanent original-file archive is outside this phase.

## Verification boundaries

Synthetic reader, journal-save, retry/replay, per-account, cleanup, cloud-hold and local-AI-hold tests exercise production paths. Simulator UI covers Files cancellation and a synthetic sample through review, date correction, confirmation, reopening and saved text. The sample button is compiled only for Debug Simulator with an explicit isolated UI-test flag. See [verification evidence](VERIFICATION.md#phone-journal-file-uploader). Independent review and a synthetic persisted pre-import schema upgrade/reopen are complete, with regression checks for Markdown headings and notification denial/failure/draft changes. Actual Files-provider access, notification presentation, OCR fidelity and acceptance of an in-place phone upgrade remain separate gates in Status. Review of imperfect OCR, conversion of legacy .doc files and semantic duplicate matching across revised documents remain disclosed limits rather than completed capabilities.
