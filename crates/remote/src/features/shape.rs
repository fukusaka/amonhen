//! serde の型から、postcard で送るときの形を文字にする。値を作りながら型をたどり、enum は項目をひとつずつ選んで
//! 全部をたどるまで繰り返す。名前のある型は `@名前` と書き、中身は `Shapes::types` に分けて持つ。

use serde::de::value::{Error as Stop, U32Deserializer};
use serde::de::{
    DeserializeOwned, DeserializeSeed, Deserializer, EnumAccess, Error, IntoDeserializer,
    MapAccess, SeqAccess, VariantAccess, Visitor,
};
use std::cell::RefCell;
use std::collections::BTreeMap;

#[derive(Default)]
struct Enum {
    variants: &'static [&'static str],
    shapes: BTreeMap<usize, String>,
    /// たどっている途中の項目（自分を含む型で、同じ項目を選び続けないように）。
    active: Vec<usize>,
}

#[derive(Default)]
pub(crate) struct Shapes {
    structs: BTreeMap<&'static str, String>,
    enums: BTreeMap<&'static str, Enum>,
    /// 値を作れなかった項目（JSON を文字列で運ぶ `Tagged`）。
    pub failed: Vec<String>,
}

impl Shapes {
    fn finished(&self) -> bool {
        self.enums
            .values()
            .all(|e| e.variants.len() == e.shapes.len())
    }

    /// `shape` に出てくる型の先に、まだたどっていない項目があるか。
    fn unfinished_in(&self, shape: &str) -> bool {
        let mut seen: Vec<String> = Vec::new();
        let mut todo = names_in(shape);
        while let Some(name) = todo.pop() {
            if seen.contains(&name) {
                continue;
            }
            if let Some(e) = self.enums.get(name.as_str()) {
                if e.shapes.len() < e.variants.len() {
                    return true;
                }
                todo.extend(e.shapes.values().flat_map(|s| names_in(s)));
            } else if let Some(s) = self.structs.get(name.as_str()) {
                todo.extend(names_in(s));
            }
            seen.push(name);
        }
        false
    }

    /// 次にたどる項目: まだのもの、なければ、その先にまだのものがある項目。
    fn choose(&self, name: &str) -> usize {
        let e = &self.enums[name];
        let free = |i: &usize| !e.active.contains(i);
        (0..e.variants.len())
            .filter(free)
            .find(|i| !e.shapes.contains_key(i))
            .or_else(|| {
                let mut known = e.shapes.iter().filter(|(i, _)| free(i));
                known.find(|(_, s)| self.unfinished_in(s)).map(|(i, _)| *i)
            })
            .or_else(|| e.shapes.keys().next().copied())
            .unwrap_or(0)
    }

    /// たどり終えた項目の数。
    fn seen(&self) -> usize {
        self.enums.values().map(|e| e.shapes.len()).sum()
    }

    /// enum `name` の項目ごとの形。
    pub fn variants(&self, name: &str) -> Vec<(&'static str, String)> {
        let e = &self.enums[name];
        let shape = |i: usize| e.shapes[&i].clone();
        let names = e.variants.iter().enumerate();
        names.map(|(i, n)| (*n, shape(i))).collect()
    }

    /// 名前のある型の中身。enum の項目は番号の順（番号で送るので、並びも形のうち）。
    pub fn types(&self) -> BTreeMap<String, String> {
        let structs = self
            .structs
            .iter()
            .map(|(n, s)| ((*n).to_owned(), s.clone()));
        let enums = self.enums.keys().map(|name| {
            let list: Vec<String> = self
                .variants(name)
                .into_iter()
                .map(|(n, s)| format!("{n}{s}"))
                .collect();
            ((*name).to_owned(), format!("enum [{}]", list.join(" | ")))
        });
        structs.chain(enums).collect()
    }
}

/// 形の文に出てくる `@名前`（`@` は除く）。
pub(super) fn names_in(shape: &str) -> Vec<String> {
    let name = |part: &str| {
        part.chars()
            .take_while(|c| c.is_alphanumeric() || *c == '_')
            .collect()
    };
    shape.split('@').skip(1).map(name).collect()
}

/// `T` の形。名前のある型の中身は `shapes` に足す。
pub(crate) fn trace<T: DeserializeOwned>(shapes: &mut Shapes) -> String {
    let cell = RefCell::new(std::mem::take(shapes));
    let text = loop {
        let before = cell.borrow().seen();
        let out = RefCell::new(String::new());
        let result = T::deserialize(Tracer {
            shapes: &cell,
            out: &out,
        });
        for e in cell.borrow_mut().enums.values_mut() {
            e.active.clear();
        }
        if cell.borrow().finished() {
            break out.into_inner();
        }
        let seen = cell.borrow().seen();
        assert!(seen > before, "形をたどれない: {:?}", result.err());
    };
    *shapes = cell.into_inner();
    text
}

#[derive(Clone, Copy)]
struct Tracer<'a> {
    shapes: &'a RefCell<Shapes>,
    out: &'a RefCell<String>,
}

impl<'a> Tracer<'a> {
    fn push(&self, text: &str) {
        self.out.borrow_mut().push_str(text);
    }

    /// 決まった数の値の並び。それぞれの形を返す。
    fn fields<'de, V: Visitor<'de>>(
        self,
        count: usize,
        visitor: V,
    ) -> (Result<V::Value, Stop>, Vec<String>) {
        let mut items = Vec::new();
        let result = visitor.visit_seq(Items {
            shapes: self.shapes,
            left: count,
            items: &mut items,
        });
        (result, items)
    }
}

struct Items<'a, 'b> {
    shapes: &'a RefCell<Shapes>,
    left: usize,
    items: &'b mut Vec<String>,
}

impl<'de> SeqAccess<'de> for Items<'_, '_> {
    type Error = Stop;

    fn next_element_seed<S: DeserializeSeed<'de>>(
        &mut self,
        seed: S,
    ) -> Result<Option<S::Value>, Stop> {
        if self.left == 0 {
            return Ok(None);
        }
        self.left -= 1;
        let out = RefCell::new(String::new());
        let result = seed.deserialize(Tracer {
            shapes: self.shapes,
            out: &out,
        });
        self.items.push(out.into_inner());
        result.map(Some)
    }
}

struct OneEntry<'a> {
    tracer: Tracer<'a>,
    done: bool,
}

impl<'de> MapAccess<'de> for OneEntry<'_> {
    type Error = Stop;

    fn next_key_seed<K: DeserializeSeed<'de>>(
        &mut self,
        seed: K,
    ) -> Result<Option<K::Value>, Stop> {
        if std::mem::replace(&mut self.done, true) {
            return Ok(None);
        }
        seed.deserialize(self.tracer).map(Some)
    }

    fn next_value_seed<S: DeserializeSeed<'de>>(&mut self, seed: S) -> Result<S::Value, Stop> {
        self.tracer.push(", ");
        seed.deserialize(self.tracer)
    }
}

/// 同じ形が続くなら短く書く。
fn tuple(items: &[String]) -> String {
    match items {
        [first, _, _, _, ..] if items.iter().all(|i| i == first) => {
            format!("[{first}; {}]", items.len())
        }
        _ => format!("({})", items.join(", ")),
    }
}

fn record(names: &[&str], items: &[String]) -> String {
    let fields: Vec<String> = items
        .iter()
        .enumerate()
        .map(|(i, shape)| format!("{}: {shape}", names.get(i).unwrap_or(&"?")))
        .collect();
    format!("{{{}}}", fields.join(", "))
}

macro_rules! scalars {
    ($($method:ident $visit:ident $text:literal $value:expr;)*) => {
        $(fn $method<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value, Stop> {
            self.push($text);
            visitor.$visit($value)
        })*
    };
}

impl<'de, 'a> Deserializer<'de> for Tracer<'a> {
    type Error = Stop;

    // postcard と同じく、読みやすい形ではない（型によって書き方を変えるものがある）。
    fn is_human_readable(&self) -> bool {
        false
    }

    scalars! {
        deserialize_bool visit_bool "bool" false;
        deserialize_i8 visit_i8 "i8" 0;
        deserialize_i16 visit_i16 "i16" 0;
        deserialize_i32 visit_i32 "i32" 0;
        deserialize_i64 visit_i64 "i64" 0;
        deserialize_i128 visit_i128 "i128" 0;
        deserialize_u8 visit_u8 "u8" 0;
        deserialize_u16 visit_u16 "u16" 0;
        deserialize_u32 visit_u32 "u32" 0;
        deserialize_u64 visit_u64 "u64" 0;
        deserialize_u128 visit_u128 "u128" 0;
        deserialize_f32 visit_f32 "f32" 0.0;
        deserialize_f64 visit_f64 "f64" 0.0;
        deserialize_char visit_char "char" 'a';
        deserialize_str visit_str "string" "";
        deserialize_string visit_string "string" String::new();
        deserialize_bytes visit_bytes "bytes" &[];
        deserialize_byte_buf visit_byte_buf "bytes" Vec::new();
    }

    fn deserialize_any<V: Visitor<'de>>(self, _: V) -> Result<V::Value, Stop> {
        Err(Stop::custom("postcard で送れない型"))
    }

    fn deserialize_identifier<V: Visitor<'de>>(self, v: V) -> Result<V::Value, Stop> {
        self.deserialize_any(v)
    }

    fn deserialize_ignored_any<V: Visitor<'de>>(self, v: V) -> Result<V::Value, Stop> {
        self.deserialize_any(v)
    }

    fn deserialize_option<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value, Stop> {
        self.push("option<");
        let value = visitor.visit_some(self)?;
        self.push(">");
        Ok(value)
    }

    fn deserialize_unit<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value, Stop> {
        self.push("()");
        visitor.visit_unit()
    }

    fn deserialize_unit_struct<V: Visitor<'de>>(
        self,
        _: &'static str,
        visitor: V,
    ) -> Result<V::Value, Stop> {
        self.deserialize_unit(visitor)
    }

    // 包みは postcard では中身と同じ。
    fn deserialize_newtype_struct<V: Visitor<'de>>(
        self,
        _: &'static str,
        visitor: V,
    ) -> Result<V::Value, Stop> {
        visitor.visit_newtype_struct(self)
    }

    fn deserialize_seq<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value, Stop> {
        let (result, items) = self.fields(1, visitor);
        self.push(&format!("seq<{}>", items.join(", ")));
        result
    }

    fn deserialize_tuple<V: Visitor<'de>>(self, len: usize, visitor: V) -> Result<V::Value, Stop> {
        let (result, items) = self.fields(len, visitor);
        self.push(&tuple(&items));
        result
    }

    fn deserialize_tuple_struct<V: Visitor<'de>>(
        self,
        _: &'static str,
        len: usize,
        visitor: V,
    ) -> Result<V::Value, Stop> {
        self.deserialize_tuple(len, visitor)
    }

    fn deserialize_map<V: Visitor<'de>>(self, visitor: V) -> Result<V::Value, Stop> {
        self.push("map<");
        let value = visitor.visit_map(OneEntry {
            tracer: self,
            done: false,
        })?;
        self.push(">");
        Ok(value)
    }

    fn deserialize_struct<V: Visitor<'de>>(
        self,
        name: &'static str,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Stop> {
        self.push(&format!("@{name}"));
        let (result, items) = self.fields(fields.len(), visitor);
        if result.is_ok() {
            let text = record(fields, &items);
            let old = self.shapes.borrow_mut().structs.insert(name, text.clone());
            assert!(
                old.is_none_or(|o| o == text),
                "同じ名前の違う型がある: {name}"
            );
        }
        result
    }

    fn deserialize_enum<V: Visitor<'de>>(
        self,
        name: &'static str,
        variants: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Stop> {
        self.push(&format!("@{name}"));
        let index = {
            let mut shapes = self.shapes.borrow_mut();
            let e = shapes.enums.entry(name).or_default();
            assert!(
                e.variants.is_empty() || e.variants == variants,
                "同じ名前の違う型がある: {name}"
            );
            e.variants = variants;
            let index = shapes.choose(name);
            shapes.enums.get_mut(name).unwrap().active.push(index);
            index
        };
        visitor.visit_enum(Choice {
            tracer: self,
            name,
            index,
        })
    }
}

/// enum の、選んだ項目。
struct Choice<'a> {
    tracer: Tracer<'a>,
    name: &'static str,
    index: usize,
}

impl Choice<'_> {
    fn save(&self, shape: String, ok: bool) {
        let mut shapes = self.tracer.shapes.borrow_mut();
        let e = shapes.enums.get_mut(self.name).unwrap();
        e.active.retain(|i| *i != self.index);
        let first = e.shapes.insert(self.index, shape).is_none();
        let label = format!("{}.{}", self.name, e.variants[self.index]);
        if !ok && first {
            shapes.failed.push(label);
        }
    }
}

impl<'de> EnumAccess<'de> for Choice<'_> {
    type Error = Stop;
    type Variant = Self;

    fn variant_seed<S: DeserializeSeed<'de>>(self, seed: S) -> Result<(S::Value, Self), Stop> {
        let index: U32Deserializer<Stop> = (self.index as u32).into_deserializer();
        Ok((seed.deserialize(index)?, self))
    }
}

impl<'de> VariantAccess<'de> for Choice<'_> {
    type Error = Stop;

    fn unit_variant(self) -> Result<(), Stop> {
        self.save(String::new(), true);
        Ok(())
    }

    fn newtype_variant_seed<S: DeserializeSeed<'de>>(self, seed: S) -> Result<S::Value, Stop> {
        let out = RefCell::new(String::new());
        let result = seed.deserialize(Tracer {
            shapes: self.tracer.shapes,
            out: &out,
        });
        self.save(format!("({})", out.into_inner()), result.is_ok());
        result
    }

    fn tuple_variant<V: Visitor<'de>>(self, len: usize, visitor: V) -> Result<V::Value, Stop> {
        let (result, items) = self.tracer.fields(len, visitor);
        self.save(format!("({})", items.join(", ")), result.is_ok());
        result
    }

    fn struct_variant<V: Visitor<'de>>(
        self,
        fields: &'static [&'static str],
        visitor: V,
    ) -> Result<V::Value, Stop> {
        let (result, items) = self.tracer.fields(fields.len(), visitor);
        self.save(record(fields, &items), result.is_ok());
        result
    }
}
