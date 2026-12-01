// Synthetic acceptance input only; never imported by the app or deployed worker.
// Constrain the answer itself: an instruction alone permits a short explanation.
export function longRequestFixture(proof, count = 28000) {
  if (!/^[A-Za-z0-9_-]{1,80}$/.test(proof) || !Number.isInteger(count) || count < 1 || count > 28000) throw Error('Invalid synthetic fixture');
  return {
    expected: {proof, count},
    body: {
      model: 'gpt-6-luna', store: false,
      instructions: 'Synthetic transport acceptance. Return the exact object required by the schema.',
      input: 'Return the schema-constrained synthetic proof and journal. No real journal data is supplied.',
      max_output_tokens: 65536, reasoning: {effort: 'low'},
      text: {format: {type: 'json_schema', strict: true, name: 'full_session_journal', schema: {
        type: 'object', properties: {
          proof: {type: 'string', enum: [proof]},
          journal: {type: 'array', minItems: count, maxItems: count, items: {type: 'integer', enum: [0,1,2,3,4,5,6,7,8,9]}},
        }, required: ['proof', 'journal'], additionalProperties: false,
      }}},
    },
  };
}

export function verifyLongRequestAnswer(answer, expected, dispatchedMilliseconds, minimumMilliseconds = 150000) {
  // Check content before duration, retaining distinct causes for a bad fixture,
  // an incomplete provider result and an otherwise valid response that is fast.
  if (answer?.status !== 'completed' || typeof answer.id !== 'string') throw Error('Provider answer incomplete');
  const text = (answer.output ?? []).flatMap(i => i.content ?? []).filter(c => c.type === 'output_text').map(c => c.text).join('');
  let actual;
  try { actual = JSON.parse(text); } catch { throw Error('Synthetic answer is not JSON'); }
  if (actual?.proof !== expected.proof || !Array.isArray(actual.journal) || actual.journal.length !== expected.count || actual.journal.some(n => !Number.isInteger(n) || n < 0 || n > 9)) throw Error('Synthetic answer differs from required full output');
  if (!Number.isFinite(dispatchedMilliseconds) || dispatchedMilliseconds <= minimumMilliseconds) throw Error('Complete answer did not exceed the required dispatched duration');
  return {responseID: answer.id, dispatchedMilliseconds, usage: answer.usage};
}
