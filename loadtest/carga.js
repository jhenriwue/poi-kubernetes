// Teste de carga com taxa de chegada controlada (ramping-arrival-rate): o k6 inicia N requisições por
// segundo, independentemente do tempo de resposta, como clientes que chegam de fora. Assim a demanda é a
// mesma em todos os cenários, e o efeito do HPA/VPA aparece no tempo de resposta e nos erros.
//
//   k6 run -e APP=cpu -e PERFIL=degraus -e REF=20 loadtest/carga.js
//
// APP:    cpu | mem | io
// REF:    taxa de referência da app (req/s), calibrada no piloto: a vazão que 2 réplicas fixas sustentam.
// PERFIL: degraus (experimento, ~16 min) | rampa (piloto: sobe até 3×REF para achar a saturação)
//         | demo (demonstração em sala, 6 min: ocioso, alta e pico)
// LB:     endereço do load balancer (padrão http://150.165.85.77)
import http from 'k6/http';
import { check } from 'k6';

const APP = __ENV.APP || 'cpu';
const REF = Number(__ENV.REF || 10);
const PERFIL = __ENV.PERFIL || 'degraus';
const LB = __ENV.LB || 'http://150.165.85.77';

const ALVOS = {
  cpu: `${LB}:14001/work?iterations=100000`,
  mem: `${LB}:14002/work?size_mb=128&passes=4&hold_ms=400`,
  io: `${LB}:14003/work?size_kb=1024`,
};

// Cada degrau: rampa de 20 s até a nova taxa e permanência no nível.
function degrau(fracao, minutos) {
  const alvo = Math.max(1, Math.round(REF * fracao));
  return [{ target: alvo, duration: '20s' }, { target: alvo, duration: `${minutos * 60 - 20}s` }];
}

const PERFIS = {
  // ocioso → baixa → média → alta → pico → baixa (descida), 16 min no total
  degraus: [
    ...degrau(0.1, 2),
    ...degrau(0.25, 3),
    ...degrau(0.5, 3),
    ...degrau(1.0, 3),
    ...degrau(1.5, 3),
    ...degrau(0.25, 2),
  ],
  rampa: [{ target: Math.round(REF * 3), duration: '6m' }],
  // versão curta para a demonstração em sala: 1 min ocioso, 2 min na REF e 3 min no pico
  demo: [
    ...degrau(0.1, 1),
    ...degrau(1.0, 2),
    ...degrau(1.5, 3),
  ],
};

export const options = {
  discardResponseBodies: true,
  summaryTrendStats: ['avg', 'min', 'med', 'max', 'p(90)', 'p(95)', 'p(99)'],
  systemTags: ['status', 'expected_response', 'error_code'],
  scenarios: {
    carga: {
      executor: 'ramping-arrival-rate',
      startRate: PERFIL === 'rampa' ? 1 : Math.max(1, Math.round(REF * 0.1)),
      timeUnit: '1s',
      preAllocatedVUs: 50,
      maxVUs: 1000,
      stages: PERFIS[PERFIL],
    },
  },
};

export default function () {
  const r = http.get(ALVOS[APP], { timeout: '30s' });
  check(r, { 'status 200': (x) => x.status === 200 });
}

export function handleSummary(data) {
  const m = data.metrics;
  const d = m.http_req_duration.values;
  const linha = `${APP} ${PERFIL} REF=${REF}: ${m.http_reqs.values.count} req, ` +
    `${m.http_reqs.values.rate.toFixed(1)} req/s, falhas ${(m.http_req_failed.values.rate * 100).toFixed(2)}%, ` +
    `p50 ${d.med.toFixed(0)} ms, p95 ${d['p(95)'].toFixed(0)} ms, máx ${d.max.toFixed(0)} ms\n`;
  return {
    stdout: linha,
    [`${__ENV.OUT || '.'}/resumo.json`]: JSON.stringify({ app: APP, perfil: PERFIL, ref: REF, metrics: m }, null, 1),
  };
}
