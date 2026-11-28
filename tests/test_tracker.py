import unittest
from backend.tracker import validate
G={'Stock In':'Edit','Work Order Tracker':'Edit','Route: Fabrication':'Edit','Route: Bought Out':'View'}
class TrackerValidation(unittest.TestCase):
    def draft(self):
        return {'number':'TEST-WO','route':'Fabrication','stage':'Packing','date':'2026-01-01','location':'Bakrol warehouse','items':[{'id':'L1','stamp':'1:','serials':['X1','X2'],'cost':'0'}]}
    def test_packing(self):
        self.assertEqual(validate(G,self.draft())['items'][0]['cost'],'0')
    def test_duplicate_serial(self):
        d=self.draft();d['items'][0]['serials']=['A','a']
        with self.assertRaises(ValueError):validate(G,d)
    def test_duplicate_line(self):
        d=self.draft();d['items'].append(d['items'][0])
        with self.assertRaises(ValueError):validate(G,d)
    def test_missing_stamp(self):
        d=self.draft();d['items'][0].pop('stamp')
        with self.assertRaises(ValueError):validate(G,d)
    def test_route_edit(self):
        d=self.draft();d['route']='Bought Out';d['stage']='Received'
        with self.assertRaises(PermissionError):validate(G,d)
    def test_cost(self):
        d=self.draft();d['items'][0]['cost']='NaN'
        with self.assertRaises(ValueError):validate(G,d)
    def test_stage(self):
        d={'number':'TEST-WO','route':'Fabrication','stage':'Welding','items':[{'id':'L1','stamp':'1:'}]}
        self.assertEqual(validate(G,d)['stage'],'Welding')

    def test_packing_requires_stock_in(self):
        with self.assertRaises(PermissionError):validate(dict(G, **{'Stock In':'View'}),self.draft())
