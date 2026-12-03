import json
import unittest
from workflow_github_transport import ProtectedGitHubTransport
from workflow_private_reader import PUBLIC_REPO, PRIVATE_REPO, ReceiptUnavailable

class Response:
    status = 201
    def __enter__(self): return self
    def __exit__(self, *args): pass
    def read(self, maximum): return b'{}'
class Opener:
    def __init__(self): self.calls = []; self.fail = False
    def open(self, request, timeout):
        self.calls.append(request)
        if self.fail: raise TimeoutError('synthetic uncertain acknowledgement')
        return Response()

class TransportTests(unittest.TestCase):
    def setUp(self):
        self.opener = Opener()
        self.transport = ProtectedGitHubTransport('synthetic-public-workflow', 'synthetic-private-data', self.opener)
    def testSeparateScopedIdentityAndFixedDestinations(self):
        self.transport.write(PUBLIC_REPO, '/git/refs', 'POST', dict(ref='refs/heads/submission/'+'a'*24, sha='b'*40))
        self.transport.write(PRIVATE_REPO, '/contents/batches/'+'c'*32+'/input.zip.enc', 'PUT',
                             dict(message='synthetic', branch='main', content='c3ludGhldGlj'))
        self.assertEqual(self.opener.calls[0].get_header('Authorization'), 'Bearer synthetic-public-workflow')
        self.assertEqual(self.opener.calls[1].get_header('Authorization'), 'Bearer synthetic-private-data')
    def testNoArbitraryRepoEndpointDeleteOrBranchUpdate(self):
        for repo,path,method,body in [('foreign/repo','/git/refs','POST',{}),
                                     (PUBLIC_REPO,'/git/refs/heads/main','PATCH',{}),
                                     (PRIVATE_REPO,'/contents/unrelated','PUT',{}),
                                     (PUBLIC_REPO,'/actions/workflows/other.yml/dispatches','POST',{})]:
            with self.assertRaises(ValueError): self.transport.write(repo,path,method,body)
        self.assertFalse(self.opener.calls)
    def testAmbiguousWriteMakesExactlyOneRequest(self):
        self.opener.fail = True
        with self.assertRaises(ReceiptUnavailable):
            self.transport.write(PUBLIC_REPO, '/git/refs', 'POST',
                dict(ref='refs/heads/submission/'+'a'*24, sha='b'*40))
        self.assertEqual(len(self.opener.calls), 1)

if __name__ == '__main__': unittest.main()
