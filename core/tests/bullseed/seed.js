// Fills database 1 with queues written by the real libraries, for the tests to read.
const Bull = require('bull');
const { Queue, Worker } = require('bullmq');
// Version 5 keeps a paused queue's jobs in another list than version 6.
const { Queue: Queue5 } = require('bullmq5');

const redis = { host: 'bambootable-test-redis', port: 6379, password: 'bamboo-test-pw', db: 1 };
const data = (outcome) => ({ to: 'ana@example.com', outcome });
const later = 60 * 60 * 1000;

// One job each: done, failed, then one that never ends and keeps the only worker busy.
async function work(job) {
  if (job.data.outcome === 'fail') throw new Error('SMTP connection refused');
  if (job.data.outcome === 'hang') return new Promise(() => {});
  return { sent: true };
}

function until(check) {
  return new Promise((resolve, reject) => {
    const started = Date.now();
    const poll = async () => {
      if (await check()) return resolve();
      if (Date.now() - started > 15000) return reject(new Error('seeding timed out'));
      setTimeout(poll, 50);
    };
    poll();
  });
}

async function fill(queue, startWorker) {
  for (const outcome of ['done', 'fail', 'hang']) await queue.add('send-welcome', data(outcome), { attempts: 1 });
  startWorker();
  await until(async () => (await queue.getActiveCount()) === 1 && (await queue.getFailedCount()) === 1);
  await queue.add('send-welcome', data('waits'));
  await queue.add('send-welcome', data('waits'));
  await queue.add('send-welcome', data('delayed'), { delay: later });
}

(async () => {
  const legacy = new Bull('legacy', { redis });
  await fill(legacy, () => legacy.process('send-welcome', work));

  const modern = new Queue('modern', { connection: redis });
  await fill(modern, () => new Worker('modern', work, { connection: redis }));

  const paused = new Queue('paused', { connection: redis });
  await paused.pause();
  await paused.add('send-welcome', data('waits'));

  const paused5 = new Queue5('paused5', { connection: redis });
  await paused5.add('send-welcome', data('waits'));
  await paused5.pause();
  await paused5.add('send-welcome', data('waits'));

  // Leaves the busy jobs active, as a running server would.
  process.exit(0);
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
