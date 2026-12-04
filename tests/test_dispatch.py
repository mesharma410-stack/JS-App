import unittest
from backend.dispatch import validate
G={'Stock Out':'Edit','Route: Bought Out':'Edit'}
class DispatchValidation(unittest.TestCase):
    def draft(self):
        return {'action':'create','number':'TEST-WO','location':'Bakrol warehouse','mode':'Partial','date':'2026-01-01','serials':['A','B']}
    def test_create(self):self.assertEqual(validate(G,self.draft())['serials'],['A','B'])
    def test_duplicates(self):
        d=self.draft();d['serials']=['A','a']
        with self.assertRaises(ValueError):validate(G,d)
    def test_no_edit(self):
        with self.assertRaises(PermissionError):validate(dict(G,**{'Stock Out':'View'}),self.draft())
    def test_reverse(self):
        self.assertEqual(validate(G,{'action':'reverse','id':'D1','version':'1'})['version'],'1')
    def test_bad_version(self):
        with self.assertRaises(ValueError):validate(G,{'action':'reverse','id':'D1','version':'0'})
