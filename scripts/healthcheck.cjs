const http = require('node:http');
const Redis = require('ioredis');

const redis = new Redis(process.env.REDIS_URL, {
  lazyConnect: true,
  connectTimeout: 3000,
  retryStrategy: () => null,
  maxRetriesPerRequest: 0,
});
redis.on('error', () => {});
const httpReady = new Promise((resolve, reject) => {
  const request = http.get({
    hostname: '127.0.0.1', port: process.env.PORT || 3002, path: '/api/v1/health/ready',
  }, response => {
    response.resume();
    response.statusCode === 200 ? resolve() : reject(new Error('API is not ready'));
  });
  request.setTimeout(3000, () => request.destroy(new Error('Readiness timed out')));
  request.on('error', reject);
});
const deadline = setTimeout(() => process.exit(1), 4500);
Promise.all([httpReady, redis.connect().then(() => redis.ping())])
  .then(() => { process.exitCode = 0; })
  .catch(() => { process.exitCode = 1; })
  .finally(() => { clearTimeout(deadline); redis.disconnect(); });
