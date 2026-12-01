const switchRoot = '/opt/switch';
const subRoot = '/opt/bswitchsub';
const py = (folder) => `${switchRoot}/${folder}/.venv/bin/python`;
const app = (name, cwd, script, interpreter) => ({
  name, cwd, script, interpreter, exec_mode: 'fork', instances: 1,
  autorestart: true, watch: false, min_uptime: '10s', max_restarts: 15,
  restart_delay: 3000,
});

module.exports = { apps: [
  app('switch-backend', `${switchRoot}/backend`, 'dist/src/main.js', 'node'),
  app('bswitchsub', subRoot, 'src/server.js', 'node'),
  app('fs-curl', `${switchRoot}/freeswitch-curl-service`, 'route_server.py', py('freeswitch-curl-service')),
  app('esl-poller', `${switchRoot}/freeswitch-curl-service`, 'esl_poller.py', py('freeswitch-curl-service')),
  app('billing-cdr', `${switchRoot}/cdr-service`, 'cdr_server.py', py('cdr-service')),
  app('livecall-to-cdr', `${switchRoot}/cdr-service`, 'livecall_to_cdr/worker.py', py('cdr-service')),
  app('billing-cache-api', `${switchRoot}/billing-engine`, 'api_server.py', py('billing-engine')),
  app('billing-rating-worker', `${switchRoot}/billing-engine`, 'billing_worker.py', py('billing-engine')),
  app('bal-watch', `${switchRoot}/billing-engine`, 'bal_watch_worker.py', py('billing-engine')),
] };
