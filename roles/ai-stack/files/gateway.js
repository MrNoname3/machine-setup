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
    var paths = ['/_llm/v1/models', '/_localai/v1/models'];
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
        { name: 'localai', path: '/_health_localai/readyz' },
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

// Unload every ollama model. The two servers share one GPU without knowing
// about each other, and a resident LLM plus the image model do not fit in it
// together. A failed eviction is logged and the caller carries on regardless.
async function evictLlm(r) {
    var ps = await ask(r, '/_llm/api/ps');
    try {
        var loaded = ps.status === 200 ? (JSON.parse(ps.body).models || []) : [];
        for (var i = 0; i < loaded.length; i++) {
            await r.subrequest('/_llm/api/generate', {
                method: 'POST',
                body: JSON.stringify({ model: loaded[i].name, keep_alive: 0 }),
            });
        }
        // The unload request returns before the memory is free.
        for (var n = 0; loaded.length && n < 50; n++) {
            ps = await ask(r, '/_llm/api/ps');
            if (ps.status !== 200 || !(JSON.parse(ps.body).models || []).length) {
                break;
            }
            await new Promise(function (done) { setTimeout(done, 200); });
        }
    } catch (e) {
        r.error('images: evicting ollama: ' + e);
    }
}

// Stop every model localai has loaded, speech included: the image model needs
// nearly the whole card while it works.
async function evictLocalai(r) {
    try {
        var sys = await ask(r, '/_localai/system');
        var loaded = sys.status === 200 ? (JSON.parse(sys.body).loaded_models || []) : [];
        for (var i = 0; i < loaded.length; i++) {
            await r.subrequest('/_localai/backend/shutdown', {
                method: 'POST',
                body: JSON.stringify({ model: loaded[i].id }),
            });
        }
    } catch (e) {
        r.error('images: evicting localai: ' + e);
    }
}

// The model a JSON or multipart image request names.
function requestedModel(r) {
    var body = r.requestText || '';
    try {
        return JSON.parse(body).model;
    } catch (e) {
        var m = body.match(/name="model"\r\n\r\n([^\r]*)/);
        return m ? m[1] : undefined;
    }
}

// An image request runs with the GPU to itself: every other model, ollama's
// and localai's, is stopped first, and the image model once the answer is in,
// so that it does not sit on the card until the idle watchdog comes round.
async function images(r) {
    await evictLlm(r);
    await evictLocalai(r);
    var res = await r.subrequest('/_images' + r.uri.slice('/v1/images'.length), {
        method: r.method,
        args: r.variables.args || '',
    });
    var model = requestedModel(r);
    if (model) {
        await r.subrequest('/_localai/backend/shutdown', {
            method: 'POST',
            body: JSON.stringify({ model: model }),
        });
    }
    if (res.headersOut['Content-Type']) {
        r.headersOut['Content-Type'] = res.headersOut['Content-Type'];
    }
    r.return(res.status, res.responseBuffer);
}

export default { models, health, images };
