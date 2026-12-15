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
    const response = await env.ASSETS.fetch(request);
    const headers = new Headers(response.headers);
    const origin = env.SUPABASE_URL ? new URL(env.SUPABASE_URL).origin : '';
    headers.set('Content-Security-Policy', "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self' "+origin+"; img-src 'self' blob: "+origin+"; media-src 'self' blob:; object-src 'none'; base-uri 'self'; frame-ancestors 'none'");
    headers.set('Permissions-Policy','camera=(self), microphone=(self), geolocation=()');
    headers.set('Referrer-Policy','no-referrer');
    headers.set('X-Content-Type-Options','nosniff');
    headers.set('Cache-Control','no-store');
    return new Response(response.body,{status:response.status,headers});
  }
};
