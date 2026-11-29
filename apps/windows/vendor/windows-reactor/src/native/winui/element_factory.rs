use super::*;
use std::collections::HashSet;
use windows_core::*;
use windows_reference::IReference;

const ESTIMATED_ROW_HEIGHT: f64 = 24.0;

implement_decl! {
    impl ReactorElementFactory as pub ReactorElementFactory_Impl: [IElementFactory]
}

pub struct ReactorElementFactory {
    collection: NodeId,
    identity: WindowToken,
    requests: Rc<RefCell<Vec<NativeWork<RealizationRequest>>>>,
    source_revision: Rc<Cell<u64>>,
    shells: Rc<RealizedShells>,
    wake: EventSink,
}

pub struct VirtualHandle {
    host: VirtualHost,
    shells: Rc<RealizedShells>,
    source: windows_collections::IObservableVector<IInspectable>,
    source_revision: Rc<Cell<u64>>,
}

enum VirtualHost {
    Repeater {
        _factory: IElementFactory,
        repeater: bindings::ItemsRepeater,
    },
    // The ListView makes its own item containers (ListViewItem) and virtualizes them. Its item
    // template is an empty ContentControl, the shell: when a container is prepared for an item,
    // the item's view is realized into the container's shell.
    List {
        list: bindings::ListView,
        containers: Rc<ListContainers>,
        _changing: EventRevoker,
    },
}

impl VirtualHandle {
    #[allow(clippy::too_many_arguments)]
    pub fn create(
        identity: WindowToken,
        collection: NodeId,
        kind: MountedKind,
        item_count: usize,
        source_revision: u64,
        item_min_height: Option<f64>,
        requests: Rc<RefCell<Vec<NativeWork<RealizationRequest>>>>,
        wake: EventSink,
    ) -> Result<Self> {
        let source_revision = Rc::new(Cell::new(source_revision));
        let values = item_values(item_count)?;
        let source: windows_collections::IObservableVector<IInspectable> = values.into();
        let (host, shells) = match kind {
            MountedKind::ListView => {
                let shells = Rc::new(RealizedShells::for_list());
                let list = bindings::ListView::new()?;
                let items = list.cast::<IItemsControl>()?;
                // The ListView sets a container's Content to its item, so the shell comes from the
                // item template rather than being put into the container.
                items.SetItemTemplate(
                    &XamlReader::Load(LIST_ITEM_TEMPLATE)?.cast::<DataTemplate>()?,
                )?;
                items.SetItemsSource(&source)?;
                let containers = Rc::new(ListContainers::default());
                let changing_handler = ListContainerChanges {
                    collection,
                    identity,
                    item_min_height,
                    requests,
                    source_revision: Rc::clone(&source_revision),
                    shells: Rc::clone(&shells),
                    containers: Rc::clone(&containers),
                    wake,
                };
                // The ListView does not take an error from this handler. A container left without
                // a shell stays empty until it is prepared again.
                let changing = list.cast::<IListViewBase>()?;
                let changing = changing.ContainerContentChanging(move |_, args| {
                    if let Some(args) = args.as_ref() {
                        _ = changing_handler.changed(args);
                    }
                })?;
                (
                    VirtualHost::List {
                        list,
                        containers,
                        _changing: changing,
                    },
                    shells,
                )
            }
            _ => {
                let shells = Rc::new(RealizedShells::default());
                let factory = ReactorElementFactory::create(
                    identity,
                    collection,
                    requests,
                    Rc::clone(&source_revision),
                    Rc::clone(&shells),
                    wake,
                );
                let repeater = bindings::ItemsRepeater::new()?;
                repeater.SetItemTemplate(&factory)?;
                repeater.SetItemsSource(&source)?;
                (
                    VirtualHost::Repeater {
                        _factory: factory,
                        repeater,
                    },
                    shells,
                )
            }
        };
        Ok(Self {
            host,
            shells,
            source,
            source_revision,
        })
    }

    pub fn ui_element(&self) -> Result<UIElement> {
        match &self.host {
            VirtualHost::Repeater { repeater, .. } => repeater.cast(),
            VirtualHost::List { list, .. } => list.cast(),
        }
    }

    /// The ListView of a virtual ListView (it is also the node's handle).
    pub fn list(&self) -> Option<&bindings::ListView> {
        match &self.host {
            VirtualHost::List { list, .. } => Some(list),
            VirtualHost::Repeater { .. } => None,
        }
    }

    #[cfg(feature = "test")]
    pub fn repeater(&self) -> Option<&bindings::ItemsRepeater> {
        match &self.host {
            VirtualHost::Repeater { repeater, .. } => Some(repeater),
            VirtualHost::List { .. } => None,
        }
    }

    pub fn reset(&self, item_count: usize, source_revision: u64) -> Result<()> {
        let values = item_values(item_count)?;
        self.source_revision.set(source_revision);
        let VirtualHost::List {
            list, containers, ..
        } = &self.host
        else {
            return self.source.ReplaceAll(&values);
        };
        // The reset already retired every realized row, so the shells are let go without waiting
        // for a recycle.
        for (_, token) in containers.take_all() {
            self.shells.release(token)?;
        }
        // Replacing the items clears the selection. Keep the selected position, as the Pump still
        // expects it (a new selection is set after the reset).
        let selector = list.cast::<ISelector>()?;
        let selected = selector.SelectedIndex()?;
        self.source.ReplaceAll(&values)?;
        if selected >= 0 && usize::try_from(selected).is_ok_and(|selected| selected < item_count) {
            selector.SetSelectedIndex(selected)?;
        }
        Ok(())
    }

    pub fn set_content(
        &self,
        container: RealizedContainer,
        content: Option<&UIElement>,
    ) -> Result<()> {
        let shell = self
            .shells
            .borrow()
            .shell(container)
            .ok_or_else(|| Error::new(E_FAIL, "missing realized container"))?;
        if let Some(content) = content {
            shell.SetContent(content)
        } else {
            shell.SetContent(None::<&IInspectable>)
        }
    }

    pub fn clear_content(&self, container: RealizedContainer) -> Result<()> {
        self.shells.clear_content(container)
    }

    pub fn acknowledge_recycle(&self, container: RealizedContainer) -> Result<()> {
        self.shells.acknowledge_recycle(container)
    }

    #[cfg(feature = "test")]
    pub fn shell_counts(&self) -> (usize, usize) {
        (self.shells.len(), self.shells.retired_len())
    }
}

/// The ListView's item containers that hold a shell, by the container's identity.
#[derive(Default)]
struct ListContainers {
    shells: RefCell<HashMap<usize, (SelectorItem, RealizedContainer)>>,
}

impl ListContainers {
    fn identity(container: &SelectorItem) -> Result<usize> {
        Ok(container.cast::<IUnknown>()?.as_raw() as usize)
    }

    fn insert(&self, container: SelectorItem, token: RealizedContainer) -> Result<()> {
        let identity = Self::identity(&container)?;
        self.shells
            .borrow_mut()
            .insert(identity, (container, token));
        Ok(())
    }

    fn remove(&self, container: &SelectorItem) -> Result<Option<RealizedContainer>> {
        let identity = Self::identity(container)?;
        Ok(self
            .shells
            .borrow_mut()
            .remove(&identity)
            .map(|(_, token)| token))
    }

    fn take_all(&self) -> Vec<(SelectorItem, RealizedContainer)> {
        self.shells
            .borrow_mut()
            .drain()
            .map(|(_, entry)| entry)
            .collect()
    }
}

/// Handles `ContainerContentChanging` of a virtual ListView.
struct ListContainerChanges {
    collection: NodeId,
    identity: WindowToken,
    item_min_height: Option<f64>,
    requests: Rc<RefCell<Vec<NativeWork<RealizationRequest>>>>,
    source_revision: Rc<Cell<u64>>,
    shells: Rc<RealizedShells>,
    containers: Rc<ListContainers>,
    wake: EventSink,
}

impl ListContainerChanges {
    fn changed(&self, args: &ContainerContentChangingEventArgs) -> Result<()> {
        let container = args.ItemContainer()?;
        // A container that goes to the recycle queue, or is prepared for another item, gives its
        // row back first.
        if let Some(token) = self.containers.remove(&container)? {
            if self.shells.recycle_container(token)? {
                self.queue(RealizationRequest::Recycle {
                    collection: self.collection,
                    container: token,
                    source_revision: self.source_revision.get(),
                });
            }
        }
        if args.InRecycleQueue()? {
            return Ok(());
        }
        let index = usize::try_from(args.ItemIndex()?)
            .map_err(|_| Error::new(E_FAIL, "negative item index"))?;
        let shell = container
            .cast::<bindings::ContentControl>()?
            .ContentTemplateRoot()?
            .cast::<bindings::ContentControl>()?;
        let token = self.shells.adopt(shell);
        if let Some(height) = self.item_min_height {
            container
                .cast::<IFrameworkElement>()?
                .SetMinHeight(height)?;
        }
        self.containers.insert(container, token)?;
        self.queue(RealizationRequest::Realize {
            collection: self.collection,
            container: token,
            index,
            source_revision: self.source_revision.get(),
        });
        args.SetHandled(true)
    }

    fn queue(&self, request: RealizationRequest) {
        self.requests.borrow_mut().push(NativeWork {
            identity: self.identity,
            work: request,
        });
        self.wake.wake();
    }
}

/// The item template of a virtual ListView: the shell that a realized row goes into. It passes on
/// the container's whole width and height, as a ListViewItem does for its own content.
const LIST_ITEM_TEMPLATE: &str = "<DataTemplate \
     xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation'>\
     <ContentControl IsTabStop='False' HorizontalContentAlignment='Stretch' \
     VerticalContentAlignment='Stretch'/></DataTemplate>";

fn item_values(item_count: usize) -> Result<Vec<Option<IInspectable>>> {
    (0..item_count)
        .map(|index| {
            i32::try_from(index)
                .map(|index| Some(IReference::<i32>::from(index).into()))
                .map_err(|_| Error::new(E_FAIL, "item count exceeds i32"))
        })
        .collect()
}

#[derive(Default)]
pub struct RealizedShells {
    pool: RefCell<ShellPool<bindings::ContentControl>>,
}

struct ShellPool<T> {
    available: Vec<T>,
    next: u64,
    retired: HashSet<RealizedContainer>,
    shells: HashMap<RealizedContainer, T>,
    // False when the shells belong to someone else (a ListView's item containers): a retired
    // shell is let go instead of being kept for reuse.
    reuse: bool,
}

impl<T> Default for ShellPool<T> {
    fn default() -> Self {
        Self {
            available: Vec::new(),
            next: 0,
            retired: HashSet::new(),
            shells: HashMap::new(),
            reuse: true,
        }
    }
}

impl<T: Clone> ShellPool<T> {
    fn next_container(&mut self) -> RealizedContainer {
        let value = self.next;
        self.next = value.checked_add(1).unwrap();
        RealizedContainer(value)
    }

    fn take(&mut self, create: impl FnOnce() -> Result<T>) -> Result<(RealizedContainer, T)> {
        let container = self.next_container();
        let shell = if let Some(shell) = self.available.pop() {
            shell
        } else {
            create()?
        };
        self.shells.insert(container, shell.clone());
        Ok((container, shell))
    }

    /// Gives a fresh token to a shell made elsewhere.
    fn adopt(&mut self, shell: T) -> RealizedContainer {
        let container = self.next_container();
        self.shells.insert(container, shell);
        container
    }

    fn shell(&self, container: RealizedContainer) -> Option<T> {
        self.shells.get(&container).cloned()
    }

    fn retire(&mut self, container: RealizedContainer) -> bool {
        let Some(shell) = self.shells.remove(&container) else {
            return false;
        };
        if self.reuse {
            self.available.push(shell);
        }
        self.retired.insert(container);
        true
    }

    fn release(&mut self, container: RealizedContainer) {
        if let Some(shell) = self.shells.remove(&container)
            && self.reuse
        {
            self.available.push(shell);
        }
        self.retired.remove(&container);
    }

    fn take_retired(&mut self, container: RealizedContainer) -> bool {
        self.retired.remove(&container)
    }

    fn acknowledge_recycle(&mut self, container: RealizedContainer) -> Result<()> {
        if self.shells.contains_key(&container) {
            return Err(Error::new(E_FAIL, "cannot acknowledge a live container"));
        }
        self.retired.remove(&container);
        Ok(())
    }
}

impl RealizedShells {
    /// Shells that are a ListView's item template roots (not kept for reuse).
    fn for_list() -> Self {
        Self {
            pool: RefCell::new(ShellPool {
                reuse: false,
                ..ShellPool::default()
            }),
        }
    }

    fn adopt(&self, shell: bindings::ContentControl) -> RealizedContainer {
        self.pool.borrow_mut().adopt(shell)
    }

    fn take(&self) -> Result<(RealizedContainer, UIElement)> {
        let (container, shell) = self.pool.borrow_mut().take(|| {
            let shell = bindings::ContentControl::new()?;
            shell
                .cast::<IFrameworkElement>()?
                .SetMinHeight(ESTIMATED_ROW_HEIGHT)?;
            Ok(shell)
        })?;
        let element = shell.cast()?;
        Ok((container, element))
    }

    fn recycle(&self, element: &UIElement) -> Result<Option<RealizedContainer>> {
        let Some((container, shell)) =
            self.pool
                .borrow()
                .shells
                .iter()
                .find_map(|(container, shell)| {
                    (shell.cast::<UIElement>().as_ref() == Ok(element))
                        .then(|| (*container, shell.clone()))
                })
        else {
            return Ok(None);
        };
        shell.SetContent(None::<&IInspectable>)?;
        if !self.pool.borrow_mut().retire(container) {
            return Err(Error::new(E_FAIL, "realized container retired twice"));
        }
        Ok(Some(container))
    }

    /// Clears and retires the shell of `container`. False if it was not live.
    fn recycle_container(&self, container: RealizedContainer) -> Result<bool> {
        let Some(shell) = self.pool.borrow().shell(container) else {
            return Ok(false);
        };
        shell.SetContent(None::<&IInspectable>)?;
        Ok(self.pool.borrow_mut().retire(container))
    }

    /// Clears the shell of `container` and lets it go without waiting for a recycle request.
    fn release(&self, container: RealizedContainer) -> Result<()> {
        let mut pool = self.pool.borrow_mut();
        if let Some(shell) = pool.shell(container) {
            shell.SetContent(None::<&IInspectable>)?;
        }
        pool.release(container);
        Ok(())
    }

    pub fn len(&self) -> usize {
        self.pool.borrow().shells.len()
    }

    #[cfg(feature = "test")]
    pub fn retired_len(&self) -> usize {
        self.pool.borrow().retired.len()
    }

    fn clear_content(&self, container: RealizedContainer) -> Result<()> {
        let mut pool = self.pool.borrow_mut();
        if let Some(shell) = pool.shell(container) {
            return shell.SetContent(None::<&IInspectable>);
        }
        // RecycleElement clears and retires the shell before the queued Pump work runs.
        if pool.take_retired(container) {
            Ok(())
        } else {
            Err(Error::new(E_FAIL, "missing realized container"))
        }
    }

    fn acknowledge_recycle(&self, container: RealizedContainer) -> Result<()> {
        self.pool.borrow_mut().acknowledge_recycle(container)
    }

    fn borrow(&self) -> std::cell::Ref<'_, ShellPool<bindings::ContentControl>> {
        self.pool.borrow()
    }
}

impl ReactorElementFactory {
    pub fn create(
        identity: WindowToken,
        collection: NodeId,
        requests: Rc<RefCell<Vec<NativeWork<RealizationRequest>>>>,
        source_revision: Rc<Cell<u64>>,
        shells: Rc<RealizedShells>,
        wake: EventSink,
    ) -> IElementFactory {
        ComObject::new(Self {
            collection,
            identity,
            requests,
            source_revision,
            shells,
            wake,
        })
        .into_interface()
    }

    fn queue(&self, request: RealizationRequest) {
        self.requests.borrow_mut().push(NativeWork {
            identity: self.identity,
            work: request,
        });
        self.wake.wake();
    }
}

impl IElementFactory_Impl for ReactorElementFactory_Impl {
    fn GetElement(&self, args: Ref<ElementFactoryGetArgs>) -> Result<UIElement> {
        let data = args.ok()?.Data()?;
        let index = usize::try_from(data.cast::<IReference<i32>>()?.Value()?)
            .map_err(|_| Error::new(E_FAIL, "negative item index"))?;
        let (container, element) = self.shells.take()?;
        self.queue(RealizationRequest::Realize {
            collection: self.collection,
            container,
            index,
            source_revision: self.source_revision.get(),
        });
        Ok(element)
    }

    fn RecycleElement(&self, args: Ref<ElementFactoryRecycleArgs>) -> Result<()> {
        let element = args.ok()?.Element()?;
        let container = self
            .shells
            .recycle(&element)?
            .ok_or_else(|| Error::new(E_FAIL, "element factory received an unknown shell"))?;
        self.queue(RealizationRequest::Recycle {
            collection: self.collection,
            container,
            source_revision: self.source_revision.get(),
        });
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicUsize, Ordering};

    #[test]
    fn every_shell_lifetime_gets_a_fresh_token() {
        let mut shells = ShellPool::<usize>::default();

        assert_eq!(shells.next_container(), RealizedContainer(0));
        assert_eq!(shells.next_container(), RealizedContainer(1));
    }

    #[test]
    fn shell_lifetime_token_exhaustion_panics_before_mutation() {
        let mut shells = ShellPool::<usize> {
            next: u64::MAX,
            ..Default::default()
        };

        assert!(
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| shells.next_container()))
                .is_err()
        );
        assert_eq!(shells.next, u64::MAX);
    }

    #[test]
    fn reused_physical_shell_gets_a_new_live_token() {
        let mut shells = ShellPool::<usize>::default();
        let (old, physical) = shells.take(|| Ok(42)).unwrap();

        assert!(shells.retire(old));
        assert_eq!(shells.shell(old), None);
        assert!(shells.take_retired(old));
        assert!(!shells.take_retired(old));

        let (new, reused) = shells
            .take(|| panic!("available shell was not reused"))
            .unwrap();
        assert_ne!(new, old);
        assert_eq!(reused, physical);
        assert_eq!(shells.shell(new), Some(physical));
    }

    #[test]
    fn recycle_acknowledgement_releases_only_retired_tokens() {
        let mut shells = ShellPool::<usize>::default();
        let (retired, _) = shells.take(|| Ok(42)).unwrap();
        assert!(shells.retire(retired));

        shells.acknowledge_recycle(retired).unwrap();
        assert!(shells.retired.is_empty());
        shells.acknowledge_recycle(retired).unwrap();

        let (live, _) = shells.take(|| Ok(43)).unwrap();
        assert!(shells.acknowledge_recycle(live).is_err());
    }

    #[test]
    fn adopted_shells_are_let_go_instead_of_reused() {
        let mut shells = ShellPool::<usize> {
            reuse: false,
            ..Default::default()
        };
        let first = shells.adopt(42);
        let second = shells.adopt(43);
        assert_ne!(first, second);
        assert_eq!(shells.shell(first), Some(42));

        assert!(shells.retire(first));
        shells.release(second);
        assert!(shells.available.is_empty());
        assert!(shells.take_retired(first));
        assert!(shells.retired.is_empty());
    }

    #[test]
    fn replacing_virtual_items_raises_one_source_change() {
        let source: windows_collections::IObservableVector<IInspectable> =
            item_values(2).unwrap().into();
        let changes = Arc::new(AtomicUsize::new(0));
        let observed = Arc::clone(&changes);
        let _changed = source
            .VectorChanged(move |_, _| {
                observed.fetch_add(1, Ordering::Relaxed);
            })
            .unwrap();

        source.ReplaceAll(&item_values(100).unwrap()).unwrap();

        assert_eq!(changes.load(Ordering::Relaxed), 1);
    }
}
