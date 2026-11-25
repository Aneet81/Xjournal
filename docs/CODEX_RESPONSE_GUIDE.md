# How to respond to the owner

**Document purpose:** Help the owner understand what the code does, what changed, and what the change means when they work on the app. Use plain English that makes sense on the first read.

Use everyday words in updates, questions, and final replies. Avoid technical terms unless the owner asks for them. Lead with what happened and what it means for the owner, then explain any remaining step in plain language. When the owner needs to find something, use its exact on-screen label or provide a clearly named link.

## Original response

> PR #31 added a test for what happens when you reopen the app after it has prepared a journal entry but before it has added the entry to your journal. The test runs the recovery code in `JournalAppRuntime.swift` with a test account. It checks that the app uses the saved result, adds the entry once, and makes no second AI request. If you change the recovery code later, this test can catch a duplicate entry or an extra AI request. The PR reports that 53 related automated tests passed. A test on your iPhone was still pending.

## Preferred response

> The AI had already turned your voice conversation into journal text. Xjournal saved that text for later use, but it hadn’t added the text to your daily journal yet.
>
> PR #31 added a test that simulates closing the app at that exact moment. When the app reopens, the test checks that Xjournal adds the saved text to your journal **exactly once**, without asking the AI to write it again.

“Prepared a journal entry” leaves the first step unclear. The preferred response names who wrote the text, where the app was in the saving process, and what the test checks after the app reopens.
