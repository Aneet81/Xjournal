import test from 'node:test';
import assert from 'node:assert/strict';
import {longRequestFixture, verifyLongRequestAnswer} from './hosted_long_request_fixture.mjs';
import {validResponseRequest} from '../supabase/functions/_shared/ai-request.mjs';

test('bounded fixture uses the existing organization contract and requires the full output', () => {
  const f = longRequestFixture('synthetic');
  assert.equal(validResponseRequest(f.body, 'organization'), true);
  assert.equal(f.body.text.format.schema.properties.journal.minItems, 28000);
  assert.equal(f.body.text.format.schema.properties.journal.maxItems, 28000);
  assert.ok(JSON.stringify(f.body).length < 2000);
  assert.throws(() => longRequestFixture('synthetic', 28001));
});
test('a short explanatory answer is a content failure even after a long wait', () => {
  const f = longRequestFixture('synthetic', 3);
  const answer = {id: 'saved', status: 'completed', output: [{content: [{type: 'output_text', text: JSON.stringify({proof: 'synthetic', journal: 'Cannot fit'})}]}]};
  assert.throws(() => verifyLongRequestAnswer(answer, f.expected, 155000), /full output/);
  answer.output[0].content[0].text = JSON.stringify({proof: f.expected.proof, journal: [0,1,2]});
  assert.throws(() => verifyLongRequestAnswer(answer, f.expected, 125000), /duration/);
  assert.equal(verifyLongRequestAnswer(answer, f.expected, 155000).responseID, 'saved');
  answer.status = 'incomplete';
  assert.throws(() => verifyLongRequestAnswer(answer, f.expected, 155000), /incomplete/);
});
