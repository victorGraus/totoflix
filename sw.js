/* TotoFlix — service worker
   Faz só duas coisas:
     1. guarda a casca do app (página e ícones) para abrir offline e rápido;
     2. busca a página na rede antes do cache, para o app instalado atualizar sozinho.

   NÃO intercepta mídia nem nada do googleapis.com. Dois motivos, aprendidos
   no TotoMusic:
     · o Safari não refaz requisição de mídia dentro do service worker
       (FetchEvent.respondWith received an error: TypeError: Load failed);
     · filme é arquivo grande e com pedidos Range — cache de vídeo aqui só
       atrapalharia o seek.
*/
const VERSION = 'v2.1.0';
const CACHE = 'totoflix-' + VERSION;
const CASCA = [
  './',
  './index.html',
  './manifest.webmanifest',
  './icon-192.png',
  './icon-512.png',
  './apple-touch-icon.png'
];

self.addEventListener('install', ev => {
  ev.waitUntil(
    caches.open(CACHE)
      .then(c => c.addAll(CASCA).catch(() => {}))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', ev => {
  ev.waitUntil(
    caches.keys()
      .then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', ev => {
  const req = ev.request;
  if (req.method !== 'GET') return;

  const url = new URL(req.url);

  // Tudo que não é desta origem (Drive, googleapis, miniaturas) passa direto,
  // sem respondWith. Ver comentário do topo.
  if (url.origin !== self.location.origin) return;

  // Mídia da própria origem (não existe hoje, mas fica a regra) também passa.
  if (req.destination === 'video' || req.destination === 'audio') return;

  // Página: rede primeiro, cache como reserva. É o que faz a atualização pegar.
  if (req.mode === 'navigate' || req.destination === 'document') {
    ev.respondWith(
      fetch(req)
        .then(r => {
          const copia = r.clone();
          caches.open(CACHE).then(c => c.put('./index.html', copia)).catch(()=>{});
          return r;
        })
        .catch(() => caches.match('./index.html').then(r => r || caches.match('./')))
    );
    return;
  }

  // Resto da casca: cache primeiro, rede depois, e guarda o que vier.
  ev.respondWith(
    caches.match(req).then(hit => {
      if (hit) return hit;
      return fetch(req).then(r => {
        if (r && r.ok && r.type === 'basic') {
          const copia = r.clone();
          caches.open(CACHE).then(c => c.put(req, copia)).catch(()=>{});
        }
        return r;
      });
    })
  );
});
