import unittest
from backend.allocated_receipts import validate
G={'Stock In':'Edit','Route: Bought Out':'Edit'}
class AllocatedReceiptValidation(unittest.TestCase):
    def draft(self):
        return {'number':'TEST-WO','route':'Bought Out','location':'Bakrol warehouse','date':'2026-01-01','items':[{'id':'L1','version':'1','qty':2,'serials':['A','B'],'cost':'10.50'}]}
    def test_create(self):self.assertEqual(validate(G,self.draft())['items'][0]['qty'],2)
    def test_bad_qty(self):
        d=self.draft();d['items'][0]['qty']=3
        with self.assertRaises(ValueError):validate(G,d)
    def test_duplicates(self):
        d=self.draft();d['items'][0]['serials']=['a','A']
        with self.assertRaises(ValueError):validate(G,d)
    def test_route(self):
        d=self.draft();d['route']='Fabrication'
        with self.assertRaises(PermissionError):validate(G,d)
    def test_bad_cost(self):
        d=self.draft();d['items'][0]['cost']='-1'
        with self.assertRaises(ValueError):validate(G,d)
