// What nginx cannot answer from one upstream alone: a listing built from both,
// and a health check that is only healthy when both are.

// Ask one internal location and hand back status and body.
async function ask(r, path) {
    try {
        var res = await r.subrequest(path, { method: 'GET' });
        return { status: res.status, body: res.responseText };
    } catch (e) {
        return { status: 0, body: String(e) };
    }
}

// One OpenAI-shaped listing out of both upstreams. One that is down or
// answering strangely contributes nothing rather than failing the request, so
// a working model is never hidden by a broken neighbour.
async function models(r) {
    var paths = ['/_llm/v1/models', '/_speech/v1/models'];
    var out = [];
    for (var i = 0; i < paths.length; i++) {
        var res = await ask(r, paths[i]);
        if (res.status === 200) {
            try {
                var data = JSON.parse(res.body).data || [];
                for (var j = 0; j < data.length; j++) {
                    out.push(data[j]);
                }
            } catch (e) {
                r.error('models: ' + paths[i] + ': ' + e);
            }
        }
    }
    r.headersOut['Content-Type'] = 'application/json';
    r.return(200, JSON.stringify({ object: 'list', data: out }));
}

// Healthy only when every service answers: nginx by having run this, and each
// upstream by its own probe. A caller that gets 200 can send work.
async function health(r) {
    var checks = [
        { name: 'ollama',  path: '/_health_llm/api/version' },
        { name: 'localai', path: '/_health_speech/readyz' },
    ];
    var body = { status: 'ok', nginx: 'ok' };
    for (var i = 0; i < checks.length; i++) {
        var res = await ask(r, checks[i].path);
        var up = res.status === 200;
        body[checks[i].name] = up ? 'ok' : ('unreachable (' + res.status + ')');
        if (!up) {
            body.status = 'degraded';
        }
    }
    r.headersOut['Content-Type'] = 'application/json';
    r.return(body.status === 'ok' ? 200 : 503, JSON.stringify(body) + '\n');
}

export default { models, health };
