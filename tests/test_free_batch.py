import unittest
from unittest.mock import patch
from backend.workspace import receive_free_batch
G={'Stock In':'Edit','Route: Bought Out':'Edit'}
class FreeBatchTest(unittest.TestCase):
    def draft(self):
        return {'location':'Bakrol warehouse','date':'2026-01-01','items':[
          {'product':'A','qty':1,'serials':['X'],'cost':'10'},
          {'product':'B','qty':1,'serials':['Y'],'cost':'20'}]}
    @patch('backend.workspace.receive_free',return_value={'id':'S1'})
    def test_two_rows(self,f):
        r=receive_free_batch(None,'x',G,self.draft());self.assertEqual(r['units'],2);self.assertEqual(f.call_count,2)
    @patch('backend.workspace.receive_free')
    def test_duplicate_before_writes(self,f):
        d=self.draft();d['items'][1]['serials']=['x']
        with self.assertRaises(ValueError):receive_free_batch(None,'x',G,d)
        f.assert_not_called()
    def test_permission(self):
        with self.assertRaises(PermissionError):receive_free_batch(None,'x',{'Stock In':'View'},self.draft())
