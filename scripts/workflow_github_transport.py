"""Fixed-repository one-attempt GitHub transport for the protected companion.

Credentials are host-provisioned, separate for public workflow and private data.
No instantiation performs a call. No token is accepted from report contents.
Writes have no retry, no redirect and sanitized failure. A 204 dispatch receipt
is not a run ID or municipal acceptance.
"""
import json
import re
import urllib.request
from workflow_private_reader import (GitHubReadOnly, NoRedirect, ReceiptUnavailable,
    PUBLIC_REPO, PRIVATE_REPO, need, strict)


class ProtectedGitHubTransport:
    def __init__(self, workflow_token, private_token, opener=None):
        need(all(isinstance(t, str) and bool(t.strip()) for t in (workflow_token, private_token)))
        self._tokens = {PUBLIC_REPO: workflow_token, PRIVATE_REPO: private_token}
        self._opener = opener or urllib.request.build_opener(NoRedirect())
        self._readers = {repo: GitHubReadOnly(token, opener=self._opener) for repo, token in self._tokens.items()}

    def get(self, repo, path):
        need(repo in self._readers)
        return self._readers[repo].get(repo, path)

    def write(self, repo, path, method, body):
        need(repo in self._tokens and isinstance(body, dict))
        private = repo == PRIVATE_REPO and method == 'PUT' and re.fullmatch(
            r'/contents/batches/[a-f0-9]{32}/input\.zip\.enc', path or '')
        mirror = repo == PUBLIC_REPO and method == 'POST' and path == '/git/refs'
        dispatch = repo == PUBLIC_REPO and method == 'POST' and path == '/actions/workflows/submission-branch.yml/dispatches'
        need(private or mirror or dispatch)
        if private:
            need(set(body) == {'message', 'branch', 'content'} and body['branch'] == 'main')
        if mirror:
            need(set(body) == {'ref', 'sha'} and re.fullmatch(r'refs/heads/submission/[a-f0-9]{24}', body['ref']))
            need(re.fullmatch('[a-f0-9]{40}', body['sha']))
        if dispatch:
            need(set(body) == {'ref', 'inputs'} and re.fullmatch(r'submission/[a-f0-9]{24}', body['ref']))
            need(body['inputs'].get('confirm') == 'FILE_ONE_APPROVED_REPORT')
        request = urllib.request.Request('https://api.github.com/repos/' + repo + path,
            data=json.dumps(body, separators=(',', ':')).encode(), method=method,
            headers={'Authorization': 'Bearer ' + self._tokens[repo],
                     'Accept': 'application/vnd.github+json', 'Content-Type': 'application/json',
                     'X-GitHub-Api-Version': '2022-11-28'})
        try:
            with self._opener.open(request, timeout=60) as response:
                need(response.status == (201 if private or mirror else 204))
                raw = response.read(2 * 1024 * 1024 + 1)
                if dispatch:
                    need(not raw)
                    return {}
                return strict(raw)
        except Exception:
            raise ReceiptUnavailable('write uncertain or refused; hold without replay') from None
