const fs = require('fs');

const MARKER = '<!-- torch-pr-gate -->';
const LABELS = {
  merge: { name: 'gate: merge', color: '0e8a16', description: 'PR gate passed' },
  block: { name: 'gate: do not merge', color: 'b60205', description: 'PR gate failed' },
};
const BINARY = /\.(dll|exe|pdb|zip|7z|rar|nupkg)$/i;
const ICON = { pass: '✅ Pass', fail: '❌ Fail', skip: '⏭️ Skipped' };
const NAMES = { build: 'Build (Release x64)', tests: 'Unit tests', startup: 'Startup smoke test', conflicts: 'Merge conflicts', binaries: 'Committed binaries' };

const fence = s => '```\n' + String(s).replace(/`{3,}/g, '`​``') + '\n```';
const cell = s => String(s ?? '').replace(/\|/g, '\\|').replace(/\r?\n/g, ' ');
const sleep = ms => new Promise(r => setTimeout(r, ms));

module.exports = async ({ github, context, core }) => {
  const run = context.payload.workflow_run;
  const { owner, repo } = context.repo;

  if (run.conclusion === 'cancelled') {
    core.info('Build run was cancelled; leaving the PR alone.');
    return;
  }

  const open = await github.paginate(github.rest.pulls.list, { owner, repo, state: 'open', per_page: 100 });
  const pr = open.find(p => p.head.sha === run.head_sha && p.head.repo?.full_name === run.head_repository?.full_name);
  if (!pr) {
    core.info(`No open PR has head ${run.head_sha}; it was closed or has newer commits.`);
    return;
  }

  let checks = {};
  try {
    const result = JSON.parse(fs.readFileSync('pr-gate/result.json', 'utf8').replace(/^﻿/, ''));
    if (result.sha !== run.head_sha) throw new Error(`result is for ${result.sha}`);
    checks = result.checks;
  } catch (e) {
    checks.build = { status: 'fail', summary: `Build workflow ended "${run.conclusion}" without gate results (${e.message})`, details: [] };
  }

  let mergeable = pr.mergeable;
  for (let i = 0; i < 6 && mergeable == null; i++) {
    await sleep(3000);
    mergeable = (await github.rest.pulls.get({ owner, repo, pull_number: pr.number })).data.mergeable;
  }
  checks.conflicts = mergeable === false
    ? { status: 'fail', summary: `Conflicts with ${pr.base.ref}; rebase or merge ${pr.base.ref} in`, details: [] }
    : { status: 'pass', summary: mergeable == null ? 'GitHub has not computed mergeability yet' : 'None', details: [] };

  const files = await github.paginate(github.rest.pulls.listFiles, { owner, repo, pull_number: pr.number, per_page: 100 });
  const binaries = files.filter(f => f.status !== 'removed' && BINARY.test(f.filename)).map(f => f.filename);
  checks.binaries = binaries.length
    ? { status: 'fail', summary: `${binaries.length} binary file(s) added`, details: binaries }
    : { status: 'pass', summary: 'None', details: [] };

  const failed = Object.entries(checks).filter(([, c]) => c.status === 'fail');
  const merge = failed.length === 0;

  let body = [
    MARKER,
    merge ? '## ✅ PR Gate: MERGE' : '## ⛔ PR Gate: DO NOT MERGE',
    '',
    `Commit \`${run.head_sha.slice(0, 7)}\` · [workflow run](${run.html_url})`,
    '',
    '| Check | Result | Details |',
    '|---|---|---|',
    ...Object.entries(checks).map(([k, c]) => `| ${NAMES[k] ?? k} | ${ICON[c.status] ?? c.status} | ${cell(c.summary)} |`),
  ];
  for (const [k, c] of failed) {
    if (!c.details?.length) continue;
    body.push('', `<details><summary>${NAMES[k] ?? k}: ${cell(c.summary)}</summary>`, '', fence(c.details.join('\n\n')), '', '</details>');
  }
  if (!merge) body.push('', 'Logs are in the `pr-gate` artifact of the workflow run.');
  body = body.join('\n');
  if (body.length > 60000) body = body.slice(0, 60000) + '\n\n_…truncated; see the workflow run._';

  const reviews = await github.paginate(github.rest.pulls.listReviews, { owner, repo, pull_number: pr.number, per_page: 100 });
  for (const r of reviews) {
    if (r.user?.login !== 'github-actions[bot]' || !r.body?.includes(MARKER)) continue;
    if (r.state !== 'CHANGES_REQUESTED' && r.state !== 'APPROVED') continue;
    await github.rest.pulls.dismissReview({
      owner, repo, pull_number: pr.number, review_id: r.id,
      message: `Superseded by the gate run for ${run.head_sha.slice(0, 7)}.`,
    }).catch(e => core.warning(`Could not dismiss review ${r.id}: ${e.message}`));
  }

  const event = merge ? 'APPROVE' : 'REQUEST_CHANGES';
  try {
    await github.rest.pulls.createReview({ owner, repo, pull_number: pr.number, commit_id: run.head_sha, event, body });
  } catch (e) {
    core.warning(`${event} refused (${e.message}); posting as a comment review.`);
    const note = merge
      ? '\n\n_Posted as a comment: enable "Allow GitHub Actions to create and approve pull requests" in Settings → Actions → General for a real approval._'
      : '';
    await github.rest.pulls.createReview({ owner, repo, pull_number: pr.number, commit_id: run.head_sha, event: 'COMMENT', body: body + note });
  }

  const want = merge ? LABELS.merge : LABELS.block;
  const drop = merge ? LABELS.block : LABELS.merge;
  await github.rest.issues.createLabel({ owner, repo, ...want }).catch(() => {});
  await github.rest.issues.removeLabel({ owner, repo, issue_number: pr.number, name: drop.name }).catch(() => {});
  await github.rest.issues.addLabels({ owner, repo, issue_number: pr.number, labels: [want.name] });

  await github.rest.repos.createCommitStatus({
    owner, repo, sha: run.head_sha, context: 'PR Gate', target_url: run.html_url,
    state: merge ? 'success' : 'failure',
    description: merge ? 'Merge' : `Do not merge: ${failed.map(([k]) => NAMES[k] ?? k).join(', ')}`.slice(0, 140),
  });

  core.info(`PR #${pr.number}: ${merge ? 'MERGE' : 'DO NOT MERGE'}`);
};
