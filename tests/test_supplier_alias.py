import unittest
from backend.wo_import import Master
class SupplierAliasTest(unittest.TestCase):
    def setUp(self):
        self.master=Master([
          {'productId':'A','description':'Freezer','brand':'Brand A','model':'M1','sourceModel':'M1','size':'','category':'STD'},
          {'productId':'B','description':'Chiller','brand':'Brand B','model':'M1-CHILLER','sourceModel':'M1','size':'','category':'STD'}])
    def test_alias_with_context(self):
        p,err,_=self.master.resolve({'model':'M 1','description':'Chiller','brand':'Brand B'})
        self.assertFalse(err);self.assertEqual(p['productId'],'B')
    def test_alias_ambiguous(self):
        p,err,_=self.master.resolve({'model':'M1','description':'','brand':''})
        self.assertIsNone(p);self.assertTrue(err)
    def test_canonical(self):
        p,err,_=self.master.resolve({'model':'M1-CHILLER','description':'Chiller','brand':'Brand B'})
        self.assertFalse(err);self.assertEqual(p['productId'],'B')
