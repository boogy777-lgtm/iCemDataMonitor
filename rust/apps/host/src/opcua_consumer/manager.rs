//! SDK in-memory address space. The only writable data is the scalar in a
//! station variable. A client cannot supply acquisition quality or timestamps.
use super::NAMESPACE;
use opcua::{
    server::{
        address_space::{AddressSpace, NodeType, Variable},
        diagnostics::NamespaceMetadata,
        node_manager::{
            NodeManagerBuilder, ParsedWriteValue, RequestContext, ServerContext, WriteNode,
            memory::{InMemoryNodeManager, InMemoryNodeManagerBuilder, InMemoryNodeManagerImpl},
        },
    },
    sync::RwLock,
    types::{
        AttributeId, DataEncoding, DataValue, DateTime, NumericRange, StatusCode,
        TimestampsToReturn,
    },
};

pub(super) struct BusNodes(u16);
pub(super) type Manager = InMemoryNodeManager<BusNodes>;

pub(super) fn builder() -> impl NodeManagerBuilder {
    InMemoryNodeManagerBuilder::new(|context: ServerContext, space: &mut AddressSpace| {
        let index = context
            .type_tree
            .write()
            .namespaces_mut()
            .add_namespace(NAMESPACE);
        space.add_namespace(NAMESPACE, index);
        BusNodes(index)
    })
}

pub(super) fn current(variable: &Variable) -> DataValue {
    variable.value(
        TimestampsToReturn::Both,
        &NumericRange::None,
        &DataEncoding::Binary,
        0.0,
    )
}

fn replace_value(node: &mut NodeType, item: &ParsedWriteValue) -> Result<DataValue, StatusCode> {
    let NodeType::Variable(variable) = node else {
        return Err(StatusCode::BadNotWritable);
    };
    if item.attribute_id != AttributeId::Value || !variable.is_writable() {
        return Err(StatusCode::BadNotWritable);
    }
    if item.index_range.has_range() {
        return Err(StatusCode::BadIndexRangeInvalid);
    }
    let mut local = current(variable);
    // SDK 0.19's validate_value_to_write permits some unlike scalar types.
    // The projected value has the exact Bus type and no arrays or nulls.
    let (Some(old), Some(new)) = (&local.value, &item.value.value) else {
        return Err(StatusCode::BadTypeMismatch);
    };
    if std::mem::discriminant(old) != std::mem::discriminant(new) {
        return Err(StatusCode::BadTypeMismatch);
    }
    local.value = Some(new.clone());
    local.server_timestamp = Some(DateTime::now());
    variable.set_data_value(local.clone());
    Ok(local)
}

#[async_trait::async_trait]
impl InMemoryNodeManagerImpl for BusNodes {
    // Model::update supplies values and subscription samples directly.
    async fn init(&self, _: &mut AddressSpace, _: ServerContext) {}

    fn name(&self) -> &str {
        "icem-bus"
    }

    fn namespaces(&self) -> Vec<NamespaceMetadata> {
        vec![NamespaceMetadata {
            namespace_uri: NAMESPACE.into(),
            namespace_index: self.0,
            ..Default::default()
        }]
    }

    async fn write(
        &self,
        context: &RequestContext,
        address_space: &RwLock<AddressSpace>,
        nodes: &mut [&mut WriteNode],
    ) -> Result<(), StatusCode> {
        let mut space = address_space.write();
        let tree = context.type_tree.read();
        for node in nodes {
            let item = node.value();
            let result = space
                .validate_node_write(context, item, &*tree)
                .and_then(|target| replace_value(target, item));
            let status = match result {
                Ok(value) => {
                    context.subscriptions.notify_data_change(std::iter::once((
                        value,
                        &item.node_id,
                        AttributeId::Value,
                    )));
                    StatusCode::Good
                }
                Err(status) => status,
            };
            node.set_status(status);
        }
        Ok(())
    }
}
