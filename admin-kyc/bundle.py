"""Bundle the static interview workspace for a single-file Cloudflare Worker upload."""
from pathlib import Path
import json

root = Path(__file__).parent
types = {
    "index.html":"text/html; charset=utf-8",
    "app.js":"text/javascript; charset=utf-8",
    "style.css":"text/css; charset=utf-8",
    "admin.html":"text/html; charset=utf-8",
    "admin.js":"text/javascript; charset=utf-8",
    "admin.css":"text/css; charset=utf-8",
}
assets = {name: {"type": mime, "body": (root / "public" / name).read_text()} for name, mime in types.items()}
prefix = "const assets = " + json.dumps(assets, ensure_ascii=True) + ";\n"
worker = """
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === '/config.json') {
      if (!env.SUPABASE_URL || !env.SUPABASE_ANON_KEY)
        return new Response('Workspace not configured', {status:503});
      let iceServers;
      try { iceServers = env.ICE_SERVERS_JSON ? JSON.parse(env.ICE_SERVERS_JSON) : undefined; }
      catch { return new Response('Invalid ICE configuration', {status:503}); }
      return Response.json({url:env.SUPABASE_URL, anonKey:env.SUPABASE_ANON_KEY, iceServers}, {
        headers:{'Cache-Control':'no-store','X-Content-Type-Options':'nosniff'}
      });
    }
    if (request.method !== 'GET' && request.method !== 'HEAD') return new Response('Method not allowed',{status:405});
    const adminHost = url.hostname === 'admin.bookpandit.app';
    const name = url.pathname === '/' ? (adminHost ? 'admin.html' : 'index.html') : url.pathname === '/admin' || url.pathname === '/admin/' ? 'admin.html' : url.pathname.slice(1);
    const asset = assets[name];
    if (!asset) return new Response('Not found',{status:404});
    const origin = env.SUPABASE_URL ? new URL(env.SUPABASE_URL).origin : '';
    const headers = {
      'Content-Type':asset.type,
      'Content-Security-Policy':"default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self' "+origin+"; img-src 'self' blob: "+origin+"; media-src 'self' blob:; object-src 'none'; base-uri 'self'; frame-ancestors 'none'",
      'Permissions-Policy':'camera=(self), microphone=(self), geolocation=()',
      'Referrer-Policy':'no-referrer','X-Content-Type-Options':'nosniff','Cache-Control':'no-store'
    };
    return new Response(request.method === 'HEAD' ? null : asset.body,{headers});
  }
};
"""
(root / "worker.bundle.js").write_text(prefix + worker)
