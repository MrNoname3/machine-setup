// One OpenAI-shaped listing built from both upstreams. An upstream that is
// down or answering strangely contributes nothing rather than failing the
// whole request, so a working model is never hidden by a broken neighbour.
async function models(r) {
    var paths = ['/_llm/v1/models', '/_speech/v1/models'];
    var out = [];
    for (var i = 0; i < paths.length; i++) {
        try {
            var res = await r.subrequest(paths[i], { method: 'GET' });
            if (res.status === 200) {
                var data = JSON.parse(res.responseText).data || [];
                for (var j = 0; j < data.length; j++) {
                    out.push(data[j]);
                }
            }
        } catch (e) {
            r.error('models: ' + paths[i] + ': ' + e);
        }
    }
    r.headersOut['Content-Type'] = 'application/json';
    r.return(200, JSON.stringify({ object: 'list', data: out }));
}

export default { models };
